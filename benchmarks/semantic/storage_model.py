#!/usr/bin/env python3
"""Measured vector-storage footprint for the Phase 3 semantic index (C-SEM-9).

Builds real SQLite files with one vector per asset, N = 14,979, and reports the
bytes on disk. Nothing here is a projection.

Three layouts are measured because the naive one fails the 20 MB ceiling for a
structural reason, not a quantization reason: SQLite spills any payload larger
than ~1,004 bytes on a 4 KiB page, so a 1 KiB vector stored inline costs about
one full page per row.

  A  row-per-asset   vector as a BLOB column, one row per asset (naive)
  B  chunk-256       fixed-stride vectors packed into a 256-vector BLOB per row
  C  sidecar        flat vector file + a metadata table with one row per asset

Row metadata mirrors what the app must record (C-SEM-7/8): asset id, model
identifier, revision, quantization tag, created timestamp. No text is stored.

Usage: python storage_model.py [--n 14979] [--dir /tmp]
"""

import argparse
import os
import sqlite3
import sys

MIB = 1024 * 1024
MB = 1000 * 1000

# Measured dimensions (OFFLINE-PROOF-2026-12-13.md): sentence embeddings answered
# at 512 components for en and 640 for zh-Hans/fr on the only host that had them.
CASES = [("en", 512), ("zh-Hans", 640)]
QUANT = [("f16", 2), ("i8", 1)]
CHUNK = 256                     # same batch size the spec uses to build
MODEL_ID = "com.apple.NaturalLanguage.sentenceEmbedding.v1"
CEILING_MB = 20.0


def fresh(path):
    for suffix in ("", "-wal", "-shm"):
        if os.path.exists(path + suffix):
            os.remove(path + suffix)


def measure(path):
    con = sqlite3.connect(path)
    pages = con.execute("PRAGMA page_count").fetchone()[0]
    size = con.execute("PRAGMA page_size").fetchone()[0]
    con.close()
    wal = path + "-wal"
    total = pages * size + (os.path.getsize(wal) if os.path.exists(wal) else 0)
    return total


def layout_row(path, n, stride):
    fresh(path)
    blob = b"\x00" * stride
    con = sqlite3.connect(path)
    con.execute("PRAGMA journal_mode=WAL")
    con.execute("CREATE TABLE asset_vector(asset_id INTEGER PRIMARY KEY, model_id TEXT,"
                " revision INTEGER, quant TEXT, created REAL, vector BLOB)")
    con.executemany("INSERT INTO asset_vector VALUES (?,?,?,?,?,?)",
                    ((i, MODEL_ID, 1, "f16", 1765000000.0 + i, blob) for i in range(n)))
    con.commit()
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    size = measure(path)
    con.close()
    return size


def layout_chunk(path, n, stride, page_size=4096):
    fresh(path)
    con = sqlite3.connect(path)
    con.execute("PRAGMA journal_mode=WAL")
    con.execute("PRAGMA page_size=%d" % page_size)
    con.execute("CREATE TABLE vector_chunk(chunk_id INTEGER PRIMARY KEY, model_id TEXT,"
                " revision INTEGER, quant TEXT, stride INTEGER, count INTEGER, blob BLOB)")
    con.execute("CREATE TABLE asset_index(asset_id INTEGER PRIMARY KEY, chunk_id INTEGER,"
                " slot INTEGER, created REAL)")
    rows, idx = [], []
    for c in range((n + CHUNK - 1) // CHUNK):
        count = min(CHUNK, n - c * CHUNK)
        rows.append((c, MODEL_ID, 1, "f16", stride, count, b"\x00" * (stride * count)))
        for s in range(count):
            idx.append((c * CHUNK + s, c, s, 1765000000.0 + c * CHUNK + s))
    con.executemany("INSERT INTO vector_chunk VALUES (?,?,?,?,?,?,?)", rows)
    con.executemany("INSERT INTO asset_index VALUES (?,?,?,?)", idx)
    con.commit()
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    size = measure(path)
    con.close()
    return size


def layout_sidecar(path, n, stride):
    fresh(path)
    con = sqlite3.connect(path)
    con.execute("PRAGMA journal_mode=WAL")
    con.execute("CREATE TABLE asset_vector(asset_id INTEGER PRIMARY KEY, model_id TEXT,"
                " revision INTEGER, quant TEXT, created REAL)")
    con.executemany("INSERT INTO asset_vector VALUES (?,?,?,?,?)",
                    ((i, MODEL_ID, 1, "f16", 1765000000.0 + i) for i in range(n)))
    con.commit()
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    db = measure(path)
    con.close()
    vec = path + ".vec"
    with open(vec, "wb") as fh:
        fh.truncate(n * stride)          # sparse test file, same logical size
    return db + os.path.getsize(vec), db, os.path.getsize(vec)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=14979)
    ap.add_argument("--dir", default="/tmp")
    args = ap.parse_args()
    n = args.n
    os.makedirs(args.dir, exist_ok=True)
    print("N=%d chunk=%d model_id_bytes=%d" % (n, CHUNK, len(MODEL_ID)))
    print("%-9s %-5s %10s %12s %12s %8s" % ("lang", "quant", "stride", "layout", "bytes", "MB"))
    worst = {}
    for lang, dim in CASES:
        for quant, bpc in QUANT:
            stride = dim * bpc
            a = layout_row(os.path.join(args.dir, "a.sqlite"), n, stride)
            b = layout_chunk(os.path.join(args.dir, "b.sqlite"), n, stride)
            c, cdb, cvec = layout_sidecar(os.path.join(args.dir, "c.sqlite"), n, stride)
            for name, val in (("A-row", a), ("B-chunk", b), ("C-sidecar", c)):
                worst[name] = max(worst.get(name, 0), val / MB)
                print("%-9s %-5s %10d %12s %12d %8.2f"
                      % (lang, quant, stride, name, val, val / MB))
    print()
    for name in ("A-row", "B-chunk", "C-sidecar"):
        verdict = "PASS" if worst[name] <= CEILING_MB else "FAIL (over ceiling)"
        print("%-10s worst=%.2f MB  %s" % (name, worst[name], verdict))
    ok = worst["B-chunk"] <= CEILING_MB and worst["C-sidecar"] <= CEILING_MB
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
