{
  lib,
  stdenv,
  libpng,
  mozjpeg,
  x264,
  ffmpeg-headless,
  python3,
  sqlitedbsRaw,
  version,
  jpegQuality ? 80,
  minPngBytes ? 10240,
  videoCrf ? 28,
  minMp4Bytes ? 102400,
}:
let
  # This output feeds a fixed-output image, so it must be byte-identical on
  # every architecture. aarch64 compilers fuse multiply-adds by default, and
  # x264 builds itself with -ffast-math; both let the compiler change
  # floating-point rounding, and with it encoder decisions.
  strictMath = [
    "-fno-fast-math"
    "-ffp-contract=off"
  ];
  withStrictMath =
    drv:
    drv.overrideAttrs (old: {
      env = (old.env or { }) // {
        NIX_CFLAGS_COMPILE = toString ([ (old.env.NIX_CFLAGS_COMPILE or "") ] ++ strictMath);
      };
    });
  # mozjpeg's SSE and NEON code rounds a few blocks differently. Its C code does
  # not, and costs little here: trellis quantisation has no SIMD version.
  mozjpegReproducible = (withStrictMath mozjpeg).overrideAttrs (old: {
    cmakeFlags = (old.cmakeFlags or [ ]) ++ [ "-DWITH_SIMD=OFF" ];
  });
  ffmpegReproducible = ffmpeg-headless.override { x264 = withStrictMath x264; };
in
stdenv.mkDerivation {
  pname = "bmw-ista-streamdb-transcoded";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;
  dontFixup = true;

  allowSubstitutes = false;
  preferLocalBuild = true;

  nativeBuildInputs = [
    ffmpegReproducible
    python3
  ];

  buildInputs = [
    libpng
    mozjpegReproducible
  ];

  buildPhase = ''
    runHook preBuild
    "$CC" -O3 ${toString strictMath} -Wall -Wextra \
      ${../../tools/png2mozjpeg.c} \
      -I${libpng.dev}/include -L${libpng}/lib \
      -I${mozjpegReproducible}/include -L${mozjpegReproducible}/lib \
      -Wl,-rpath,${libpng}/lib:${mozjpegReproducible}/lib \
      -lpng -ljpeg \
      -o "$PWD/png2mozjpeg"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"

    python3 - \
      ${lib.escapeShellArg "${sqlitedbsRaw}/streamdataprimitive_OTHER.sqlite"} \
      "$out/streamdataprimitive_OTHER.sqlite" \
      "$PWD/png2mozjpeg" \
      ${lib.escapeShellArg "${ffmpegReproducible}/bin/ffmpeg"} \
      ${toString jpegQuality} \
      ${toString minPngBytes} \
      ${toString videoCrf} \
      ${toString minMp4Bytes} \
      "''${NIX_BUILD_CORES:-4}" <<'PY'
    import concurrent.futures
    import os
    import sqlite3
    import struct
    import subprocess
    import sys
    import tempfile
    import threading
    import time

    (
        src_db,
        dst_db,
        png_worker_bin,
        ffmpeg_bin,
        jpeg_quality_s,
        min_png_s,
        video_crf_s,
        min_mp4_s,
        workers_s,
    ) = sys.argv[1:10]

    jpeg_quality = int(jpeg_quality_s)
    min_png_bytes = int(min_png_s)
    video_crf = int(video_crf_s)
    min_mp4_bytes = int(min_mp4_s)
    num_workers = max(1, int(workers_s))

    PNG_SIG = b"\x89PNG\r\n\x1a\n"

    thread_local = threading.local()
    active_procs = []
    procs_lock = threading.Lock()

    def get_png_worker():
        proc = getattr(thread_local, "png_proc", None)
        if proc is None or proc.poll() is not None:
            proc = subprocess.Popen(
                [png_worker_bin, str(jpeg_quality)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                bufsize=0,
            )
            thread_local.png_proc = proc
            with procs_lock:
                active_procs.append(proc)
        return proc

    def read_exact(stream, n):
        chunks = []
        remaining = n
        while remaining > 0:
            chunk = stream.read(remaining)
            if not chunk:
                return None
            chunks.append(chunk)
            remaining -= len(chunk)
        return b"".join(chunks)

    def transcode_png(blob):
        proc = get_png_worker()
        try:
            proc.stdin.write(struct.pack("<I", len(blob)))
            proc.stdin.write(blob)
            proc.stdin.flush()
            hdr = read_exact(proc.stdout, 4)
            if not hdr:
                raise EOFError("png worker closed")
            out_len = struct.unpack("<I", hdr)[0]
            if out_len == 0:
                return None
            out = read_exact(proc.stdout, out_len)
            return out
        except Exception:
            try:
                proc.kill()
                proc.wait()
            except Exception:
                pass
            thread_local.png_proc = None
            return None

    def transcode_mp4(blob):
        with tempfile.TemporaryDirectory(prefix="ista-mp4-") as tmpd:
            in_path = os.path.join(tmpd, "in.mp4")
            out_path = os.path.join(tmpd, "out.mp4")
            with open(in_path, "wb") as f:
                f.write(blob)

            base_cmd = [
                ffmpeg_bin,
                "-y",
                "-v", "error",
                "-nostdin",
                # Keep the original of a video that does not decode cleanly.
                "-xerror",
                "-i", in_path,
                "-map", "0:v:0",
                "-map", "0:a?",
                "-c:v", "libx264",
                "-crf", str(video_crf),
                "-preset", "fast",
                # Same bytes on every CPU, with SIMD still enabled.
                "-x264-params", "cpu-independent=1",
                "-pix_fmt", "yuv420p",
                "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
                "-movflags", "+faststart",
                "-threads", "1",
            ]
            res = subprocess.run(
                base_cmd + ["-c:a", "copy", out_path],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if res.returncode != 0 or not os.path.isfile(out_path) or os.path.getsize(out_path) == 0:
                res = subprocess.run(
                    base_cmd + ["-c:a", "aac", "-b:a", "96k", out_path],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            if res.returncode == 0 and os.path.isfile(out_path):
                sz = os.path.getsize(out_path)
                if 0 < sz < int(len(blob) * 0.92):
                    with open(out_path, "rb") as f:
                        return f.read()
        return None

    def process_row(row):
        rid, modified, deleted, blob = row
        if not blob:
            return (rid, modified, deleted, blob, "other", 0, 0)
        orig_len = len(blob)
        if orig_len >= min_png_bytes and blob[:8] == PNG_SIG:
            out = transcode_png(blob)
            if out and len(out) < orig_len:
                return (rid, modified, deleted, out, "png_ok", orig_len, len(out))
            return (rid, modified, deleted, blob, "png_keep", orig_len, orig_len)
        if orig_len >= min_mp4_bytes and orig_len >= 12 and blob[4:8] == b"ftyp":
            out = transcode_mp4(blob)
            if out and len(out) < orig_len:
                return (rid, modified, deleted, out, "mp4_ok", orig_len, len(out))
            return (rid, modified, deleted, blob, "mp4_keep", orig_len, orig_len)
        return (rid, modified, deleted, blob, "other", orig_len, orig_len)

    t0 = time.time()
    src = sqlite3.connect(f"file:{src_db}?mode=ro", uri=True)
    if os.path.exists(dst_db):
        os.unlink(dst_db)
    dst = sqlite3.connect(dst_db)
    dst.execute("PRAGMA page_size = 32768")
    dst.execute("PRAGMA journal_mode = OFF")
    dst.execute("PRAGMA synchronous = OFF")
    dst.execute("PRAGMA locking_mode = EXCLUSIVE")
    dst.execute("PRAGMA cache_size = -65536")

    # Recreate exact schema (tables & explicit indexes, skipping sqlite_stat* and autoindexes).
    aux_tables = []
    for obj_type, name, sql in src.execute(
        "SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END, rowid"
    ).fetchall():
        if name.startswith("sqlite_stat") or name.startswith("sqlite_autoindex"):
            continue
        dst.execute(sql)
        if obj_type == "table" and name != "streamdataprimitive":
            aux_tables.append(name)

    for tbl in aux_tables:
        rows = src.execute(f'SELECT * FROM "{tbl}"').fetchall()
        if rows:
            placeholders = ",".join("?" for _ in rows[0])
            dst.executemany(f'INSERT INTO "{tbl}" VALUES ({placeholders})', rows)
    dst.commit()

    stats = {
        "png_ok": [0, 0, 0],
        "png_keep": [0, 0, 0],
        "mp4_ok": [0, 0, 0],
        "mp4_keep": [0, 0, 0],
        "other": [0, 0, 0],
    }

    print(
        f"Transcoding streamdataprimitive_OTHER.sqlite with {num_workers} workers "
        f"(mozjpeg q={jpeg_quality}, libx264 crf={video_crf})...",
        flush=True,
    )

    total_rows = 0
    batch = []
    batch_bytes = 0
    BATCH_MAX_ROWS = 512
    BATCH_MAX_BYTES = 64 * 1024 * 1024

    def flush_batch(pool, cur_batch):
        global total_rows
        results = list(pool.map(process_row, cur_batch))
        insert_rows = []
        for rid, mod, dele, new_blob, kind, b_in, b_out in results:
            insert_rows.append((rid, mod, dele, new_blob))
            s = stats[kind]
            s[0] += 1
            s[1] += b_in
            s[2] += b_out
        dst.executemany(
            'INSERT INTO "streamdataprimitive" ("id", "modified", "deleted", "stream") VALUES (?, ?, ?, ?)',
            insert_rows,
        )
        total_rows += len(insert_rows)
        if total_rows % 25000 < len(insert_rows):
            elapsed = time.time() - t0
            p_ok = stats["png_ok"]
            m_ok = stats["mp4_ok"]
            print(
                f"  {total_rows:,} rows ({elapsed:.0f}s): "
                f"PNG {p_ok[0]:,} ({p_ok[1]/1024**3:.2f}->{p_ok[2]/1024**3:.2f} GiB), "
                f"MP4 {m_ok[0]:,} ({m_ok[1]/1024**3:.2f}->{m_ok[2]/1024**3:.2f} GiB)",
                flush=True,
            )

    with concurrent.futures.ThreadPoolExecutor(max_workers=num_workers) as pool:
        for row in src.execute(
            'SELECT "id", "modified", "deleted", "stream" FROM "streamdataprimitive" ORDER BY "id", "modified"'
        ):
            batch.append(row)
            batch_bytes += len(row[3]) if row[3] else 0
            if len(batch) >= BATCH_MAX_ROWS or batch_bytes >= BATCH_MAX_BYTES:
                flush_batch(pool, batch)
                batch.clear()
                batch_bytes = 0
        if batch:
            flush_batch(pool, batch)
            batch.clear()

    with procs_lock:
        for proc in active_procs:
            try:
                proc.stdin.write(struct.pack("<I", 0))
                proc.stdin.flush()
                proc.wait(timeout=5)
            except Exception:
                proc.kill()

    dst.commit()
    print("Running ANALYZE on transcoded database...", flush=True)
    dst.execute("ANALYZE")
    dst.commit()

    src_count = src.execute('SELECT count(*) FROM "streamdataprimitive"').fetchone()[0]
    dst_count = dst.execute('SELECT count(*) FROM "streamdataprimitive"').fetchone()[0]
    src.close()
    dst.close()

    if src_count != dst_count:
        raise RuntimeError(f"Row count mismatch: src={src_count} dst={dst_count}")

    orig_db_sz = os.path.getsize(src_db)
    new_db_sz = os.path.getsize(dst_db)
    elapsed = time.time() - t0
    print(f"\n=== streamdataprimitive_OTHER.sqlite transcoding complete in {elapsed:.1f}s ===", flush=True)
    print(f"  DB file size: {orig_db_sz/1024**3:.2f} GiB -> {new_db_sz/1024**3:.2f} GiB (saved {(orig_db_sz-new_db_sz)/1024**3:.2f} GiB)", flush=True)
    for k, (cnt, bi, bo) in stats.items():
        print(f"  {k:<10}: {cnt:7,} rows  {bi/1024**3:6.2f} GiB -> {bo/1024**3:6.2f} GiB", flush=True)
    PY

    runHook postInstall
  '';

  meta = {
    description = "Media-transcoded streamdataprimitive_OTHER.sqlite (mozjpeg + libx264) for BMW ISTA+ ${version}";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
