#!/usr/bin/env python3
"""Rewrite a System.Data.SQLite "legacy CryptoAPI" database as plain SQLite.

That codec XORs every page with the same RC4 keystream, keyed by the first 128
bits of SHA-1(password), so conversion is a constant XOR per page. ISTA itself
supports plain databases (IsDatabaseEncrypted / IsConWoyDatabaseEncrypted).

usage: decrypt-sds-rc4.py PASSWORD-FILE INPUT OUTPUT
"""
import hashlib
import sys

import numpy as np

MAGIC = b"SQLite format 3\0"
MAX_PAGE = 65536


def rc4_keystream(key: bytes, length: int) -> bytes:
    state = list(range(256))
    j = 0
    for i in range(256):
        j = (j + state[i] + key[i % len(key)]) & 255
        state[i], state[j] = state[j], state[i]
    i = j = 0
    out = bytearray()
    for _ in range(length):
        i = (i + 1) & 255
        j = (j + state[i]) & 255
        state[i], state[j] = state[j], state[i]
        out.append(state[(state[i] + state[j]) & 255])
    return bytes(out)


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as stream:
        password = stream.read().strip()
    keystream = rc4_keystream(hashlib.sha1(password).digest()[:16], MAX_PAGE)

    with open(sys.argv[2], "rb") as source, open(sys.argv[3], "wb") as target:
        header = bytes(a ^ b for a, b in zip(source.read(100), keystream))
        if not header.startswith(MAGIC):
            print("error: unexpected key or codec; header did not decrypt", file=sys.stderr)
            return 1
        page_size = int.from_bytes(header[16:18], "big")
        page_size = MAX_PAGE if page_size == 1 else page_size
        source.seek(0, 2)
        if source.tell() % page_size:
            print("error: database is not a whole number of pages", file=sys.stderr)
            return 1
        source.seek(0)
        chunk_size = 16 * 1024 * 1024
        mask = np.frombuffer(keystream[:page_size] * (chunk_size // page_size), dtype=np.uint64)
        while chunk := source.read(chunk_size):
            data = np.frombuffer(chunk, dtype=np.uint64)
            target.write((data ^ mask[: data.size]).tobytes())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
