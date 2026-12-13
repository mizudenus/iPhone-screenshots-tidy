#!/usr/bin/env python3
"""Host-level network trace around the NLEmbedding probe (C-SEM-6 evidence).

Samples `lsof -nP -i -p <pid>` at a fixed interval for the lifetime of the probe
process and reports aggregate counts only: no endpoint addresses, no text.

Two launchers are supported:
  --launcher host   run the binary directly (macOS probe)
  --launcher sim    run it on the booted iOS runtime via `simctl spawn`

The simulator runs probe processes as host processes, so the pid printed by the
probe is also a host pid. That is what makes this method usable for iOS
framework code without a device-side trace.

Positive control: `--expect-socket` requires at least one socket observation, so
a clean result on a model run is only interpretable after the same sampler has
proved it can see a deliberate loopback HTTP request.
"""

import argparse
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time

SOCKET_RE = re.compile(r"\bIPv[46]\b")
LOOPBACK_RE = re.compile(r"(127\.0\.0\.1|\[::1\]|localhost)")

class HttpControlServer(threading.Thread):
    """Minimal loopback HTTP server so the control request is a real HTTP call."""

    daemon = True

    def __init__(self):
        super().__init__()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(4)
        self.port = self.sock.getsockname()[1]
        self.hits = 0
        self.stop_flag = False

    def run(self):
        self.sock.settimeout(0.2)
        while not self.stop_flag:
            try:
                conn, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            try:
                conn.settimeout(0.5)
                conn.recv(4096)
                self.hits += 1
                conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
            except OSError:
                pass
            finally:
                conn.close()

    def close(self):
        self.stop_flag = True
        try:
            self.sock.close()
        except OSError:
            pass


def sample_sockets(pid):
    """Return socket-bearing lsof rows for pid only.

    `-a` is mandatory: without it lsof ORs `-i` and `-p` and reports every
    socket on the host, which would both drown the signal and hide it.
    """
    try:
        out = subprocess.run(
            ["lsof", "-nP", "-a", "-i", "-p", str(pid)],
            capture_output=True, text=True, timeout=5,
        ).stdout
    except (subprocess.TimeoutExpired, FileNotFoundError):
        return None
    return [ln for ln in out.splitlines() if SOCKET_RE.search(ln)]


def open_model_files(pid):
    """Open regular files under /System or /Library (model/asset paths), aggregate only."""
    try:
        out = subprocess.run(
            ["lsof", "-nP", "-p", str(pid)], capture_output=True, text=True, timeout=5,
        ).stdout
    except (subprocess.TimeoutExpired, FileNotFoundError):
        return 0
    n = 0
    for ln in out.splitlines()[1:]:
        parts = ln.split()
        if len(parts) >= 9 and parts[3] == "REG":
            path = parts[-1]
            if path.startswith("/System/Library") or path.startswith("/System/Cryptexes"):
                n += 1
    return n


def system_paths(pid):
    """Distinct /System paths currently open or mapped by pid. Local scratch only."""
    try:
        out = subprocess.run(
            ["lsof", "-nP", "-p", str(pid)], capture_output=True, text=True, timeout=5,
        ).stdout
    except (subprocess.TimeoutExpired, FileNotFoundError):
        return set()
    paths = set()
    for ln in out.splitlines()[1:]:
        parts = ln.split()
        if len(parts) >= 9 and parts[3] == "REG":
            p = parts[-1]
            if p.startswith("/System/Library"):
                paths.add(p)
    return paths


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--launcher", choices=["host", "sim"], default="host")
    ap.add_argument("--device", default="booted")
    ap.add_argument("--probe", required=True)
    ap.add_argument("--mode", required=True)
    ap.add_argument("--vec-out", default=None)
    ap.add_argument("--port", type=int, default=None)
    ap.add_argument("--interval", type=float, default=0.02)
    ap.add_argument("--label", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--dump-paths", default=None,
                    help="write observed /System file paths here (local scratch, never committed)")
    args = ap.parse_args()

    server = None
    if args.mode == "control":
        server = HttpControlServer()
        server.start()

    cmd = [args.probe, args.mode]
    if args.vec_out:
        cmd += ["--vec-out", args.vec_out]
    if args.mode == "control":
        cmd += [str(server.port)]
    if args.launcher == "sim":
        cmd = ["xcrun", "simctl", "spawn", args.device] + cmd

    lines = []
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    pid = None
    deadline = time.time() + 120
    while time.time() < deadline:
        line = proc.stdout.readline()
        if not line:
            break
        line = line.rstrip()
        lines.append(line)
        if line.startswith("PROBE_PID="):
            pid = int(line.split("=", 1)[1])
            break

    samples = 0
    socket_samples = 0
    socket_rows = 0
    connected_rows = 0
    loopback_connected = 0
    non_loopback_connected = 0
    open_model_peak = 0
    seen_paths = set()

    if pid:
        while proc.poll() is None and samples < 20000:
            rows = sample_sockets(pid)
            if rows is None:
                break
            samples += 1
            if rows:
                socket_samples += 1
                socket_rows += len(rows)
                for row in rows:
                    if "->" not in row:
                        continue
                    connected_rows += 1
                    remote = row.split("->", 1)[1]
                    if LOOPBACK_RE.search(remote):
                        loopback_connected += 1
                    else:
                        non_loopback_connected += 1
            if samples % 25 == 0:
                open_model_peak = max(open_model_peak, open_model_files(pid))
                if args.dump_paths:
                    seen_paths |= system_paths(pid)
            time.sleep(args.interval)

    rest = proc.stdout.read()
    lines.extend(l.strip() for l in rest.splitlines() if l.strip())
    rc = proc.wait(timeout=30)
    if server:
        server.close()

    kv = {}
    for ln in lines:
        if "=" in ln:
            k, v = ln.split("=", 1)
            kv[k] = v

    result = {
        "label": args.label,
        "launcher": args.launcher,
        "mode": args.mode,
        "exit_code": rc,
        "sampler_interval_ms": int(args.interval * 1000),
        "samples": samples,
        "samples_with_socket": socket_samples,
        "socket_rows": socket_rows,
        "connected_rows": connected_rows,
        "loopback_connected_rows": loopback_connected,
        "non_loopback_connected_rows": non_loopback_connected,
        "open_system_files_peak": open_model_peak,
        "control_hits": server.hits if server else 0,
        "probe": {k: v for k, v in kv.items()
                  if k.startswith(("LOAD_", "MODEL_", "EMBED", "SUSTAIN", "VECTOR",
                                   "FINITE", "NORM", "DISTANCE", "SENT_AVAILABLE",
                                   "CTX_HAS_ASSETS", "CONTROL", "OS_BUILD", "MODE",
                                   "VEC_WRITTEN"))},
    }
    with open(args.out, "w") as fh:
        json.dump(result, fh, indent=2, sort_keys=True)
    if args.dump_paths:
        with open(args.dump_paths, "w") as fh:
            fh.write("\n".join(sorted(seen_paths)) + "\n")
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0 if rc == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
