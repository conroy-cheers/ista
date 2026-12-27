{
  lib,
  stdenvNoCC,
  _7zz,
  msitools,
  python3,
  installerBundle,
  version,
}:
stdenvNoCC.mkDerivation {
  pname = "bmw-ista-extracted";
  inherit version;

  outputs = [
    "out"
    "sqlitedbs"
  ];

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  allowSubstitutes = false;
  preferLocalBuild = true;

  nativeBuildInputs = [
    _7zz
    msitools
    python3
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p msi stage "$out" "$sqlitedbs"

    echo "Extracting BMW_Group_ISTA.7z (MSI metadata)..."
    7zz x -y -bd -pnetmanbmw -omsi \
      ${lib.escapeShellArg "${installerBundle}/BMW_Group_ISTA.7z"} >/dev/null

    echo "Extracting BMW_Group_ISTA-FILES.7z natively..."
    7zz x -y -bd -pnetmanbmw -ostage \
      ${lib.escapeShellArg "${installerBundle}/BMW_Group_ISTA-FILES.7z"} >/dev/null

    python3 - \
      "$PWD/msi/BMW_Group_ISTA.x64.msi" \
      "$PWD/stage" \
      "$out" \
      "$sqlitedbs" <<'PY'
    import collections
    import json
    import os
    import re
    import shutil
    import subprocess
    import sys

    msi_path, stage_dir, out_dir, sqlitedbs_dir = sys.argv[1:5]

    EXPECTED_JOIN_BASES = {
        "BMW/ISPI/TRIC/ISTA/PSdZ/data/psdzdata/kiswb/S18A/KIS.data",
        "BMW/ISPI/TRIC/ISTA/SQLiteDBs/ConWoyDb.sqlite",
        "BMW/ISPI/TRIC/ISTA/SQLiteDBs/DiagDocDb.sqlite",
        "BMW/ISPI/TRIC/ISTA/SQLiteDBs/streamdataprimitive_OTHER.sqlite",
        "BMW/ISPI/TRIC/ISTA/SQLiteDBs/xmlvalueprimitive_DEDE.sqlite",
        "BMW/ISPI/TRIC/ISTA/SQLiteDBs/xmlvalueprimitive_ENGB.sqlite",
    }

    def export_msi_table(table):
        raw = subprocess.check_output(
            ["msiinfo", "export", msi_path, table],
            text=True,
            errors="replace",
        )
        lines = raw.splitlines()
        headers = lines[0].split("\t")
        rows = []
        for line in lines[3:]:
            if not line:
                continue
            cols = line.split("\t")
            rows.append(dict(zip(headers, cols + [""] * (len(headers) - len(cols)))))
        return rows

    # 1. Reassemble all Advanced Installer _xzw_ split chunks in numeric order,
    # unlinking each chunk right after appending to keep peak disk usage at 1x.
    xzw_re = re.compile(r"^(.*)_xzw_(\d+)$")
    chunk_groups = collections.defaultdict(list)
    for root, _dirs, files in os.walk(stage_dir):
        for name in files:
            m = xzw_re.match(name)
            if not m:
                continue
            base_name, idx_str = m.group(1), m.group(2)
            full_path = os.path.join(root, name)
            rel_base = os.path.relpath(os.path.join(root, base_name), stage_dir)
            chunk_groups[rel_base].append((int(idx_str), full_path))

    found_bases = set(chunk_groups.keys())
    if found_bases != EXPECTED_JOIN_BASES:
        raise RuntimeError(
            f"Unexpected _xzw_ split set: found={sorted(found_bases)} expected={sorted(EXPECTED_JOIN_BASES)}"
        )

    COPY_BUF = 16 * 1024 * 1024
    for rel_base in sorted(chunk_groups):
        chunks = sorted(chunk_groups[rel_base], key=lambda item: item[0])
        indices = [idx for idx, _ in chunks]
        expected_indices = list(range(1, len(chunks) + 1))
        if indices != expected_indices:
            raise RuntimeError(f"Non-contiguous _xzw_ chunks for {rel_base}: {indices}")
        base_path = os.path.join(stage_dir, rel_base)
        if not os.path.isfile(base_path):
            raise RuntimeError(f"Missing base file for split chunks: {base_path}")
        print(f"Joining {rel_base} (+{len(chunks)} chunks)...", flush=True)
        with open(base_path, "ab") as dst:
            for _idx, chunk_path in chunks:
                with open(chunk_path, "rb") as src:
                    shutil.copyfileobj(src, dst, length=COPY_BUF)
                os.unlink(chunk_path)

    # Confirm zero _xzw_ artifacts remain anywhere.
    for root, _dirs, files in os.walk(stage_dir):
        for name in files:
            if "_xzw_" in name:
                raise RuntimeError(f"Unjoined split chunk left behind: {os.path.join(root, name)}")

    # 2. Log DB sizes/headers (some ISTA DBs use SQLite encryption) and move
    # SQLiteDBs into the separate sqlitedbs output.
    stage_sqlitedbs = os.path.join(stage_dir, "BMW/ISPI/TRIC/ISTA/SQLiteDBs")
    if not os.path.isdir(stage_sqlitedbs):
        raise RuntimeError(f"Missing extracted SQLiteDBs directory: {stage_sqlitedbs}")

    moved_dbs = 0
    for entry in sorted(os.listdir(stage_sqlitedbs)):
        src_path = os.path.join(stage_sqlitedbs, entry)
        if not os.path.isfile(src_path):
            raise RuntimeError(f"Unexpected non-file entry in SQLiteDBs: {src_path}")
        size = os.path.getsize(src_path)
        hdr = b""
        if size > 0:
            with open(src_path, "rb") as f:
                hdr = f.read(16)
        kind = "sqlite3-plain" if hdr == b"SQLite format 3\x00" else f"other({hdr[:8].hex()})"
        print(f"  DB {entry}: {size:,} bytes ({kind})", flush=True)
        shutil.move(src_path, os.path.join(sqlitedbs_dir, entry))
        moved_dbs += 1
    if moved_dbs == 0:
        raise RuntimeError("No SQLiteDBs files were extracted")
    print(f"Moved {moved_dbs} database files into sqlitedbs output.", flush=True)

    # 3. Move application files into standard Wine drive_c layout.
    program_files = os.path.join(out_dir, "drive_c", "Program Files")
    program_data = os.path.join(out_dir, "drive_c", "ProgramData")
    os.makedirs(program_files, exist_ok=True)
    os.makedirs(program_data, exist_ok=True)

    shutil.move(os.path.join(stage_dir, "BMW"), os.path.join(program_files, "BMW"))
    shutil.move(
        os.path.join(stage_dir, "CommonAppDataFolder", "BMW"),
        os.path.join(program_data, "BMW"),
    )

    # Keep an empty SQLiteDBs directory as the runtime mountpoint.
    os.makedirs(os.path.join(program_files, "BMW/ISPI/TRIC/ISTA/SQLiteDBs"), exist_ok=True)

    # 4. Recreate empty directories from MSI CreateFolder table.
    dir_table = {
        r["Directory"]: (r["Directory_Parent"], r["DefaultDir"])
        for r in export_msi_table("Directory")
    }

    def resolve_msi_dir(dir_id):
        if not dir_id or dir_id not in dir_table:
            return None
        if dir_id in ("APPDIR", "ProgramFiles64Folder", "ProgramFilesFolder"):
            return program_files
        if dir_id == "CommonAppDataFolder":
            return program_data
        if dir_id == "TARGETDIR":
            return program_files
        parent, default = dir_table[dir_id]
        base = resolve_msi_dir(parent)
        if base is None:
            return None
        target = default.split(":")[0]
        if "|" in target:
            target = target.split("|", 1)[1]
        if target in ("", "."):
            return base
        return os.path.join(base, target)

    for row in export_msi_table("CreateFolder"):
        target_dir = resolve_msi_dir(row["Directory_"])
        if target_dir:
            os.makedirs(target_dir, exist_ok=True)

    # 5. Materialize MSI Registry + Environment tables into Wine system.reg & system.json.
    def expand_msi_props(val):
        return (
            val.replace("[ProgramFiles64Folder]", "C:\\Program Files\\")
               .replace("[ProgramFilesFolder]", "C:\\Program Files\\")
               .replace("[CommonAppDataFolder]", "C:\\ProgramData\\")
        )

    def normalize_reg_key(key):
        # Match Wine/nix-overlayfs Title-Case root key so merge-wine-registries
        # merges sections cleanly with base-env and wine-patches.
        if key.upper().startswith("SOFTWARE\\"):
            key = "Software\\" + key[len("SOFTWARE\\"):]
        elif key.upper() == "SOFTWARE":
            key = "Software"
        return key.replace("\\", "\\\\")

    def quote_reg_str(value):
        escaped = value.replace("\\", "\\\\").replace('"', '\\"')
        return f'"{escaped}"'

    reg_keys = collections.defaultdict(dict)

    for row in export_msi_table("Registry"):
        root_id = int(row["Root"])
        if root_id == -1:
            # Skip Advanced Installer's own uninstall bootstrapper path metadata.
            continue
        if root_id != 2:
            raise RuntimeError(f"Unexpected MSI Registry Root={root_id}: {row}")
        section = normalize_reg_key(row["Key"])
        name = quote_reg_str(row["Name"])
        value = quote_reg_str(expand_msi_props(row["Value"]))
        reg_keys[section][name] = value

    env_section = "System\\\\ControlSet001\\\\Control\\\\Session Manager\\\\Environment"
    for row in export_msi_table("Environment"):
        # MSI Environment.Name prefixes (=, -, *, +) control install/remove semantics.
        clean_name = row["Name"].lstrip("=-*+")
        reg_keys[env_section][quote_reg_str(clean_name)] = quote_reg_str(
            expand_msi_props(row["Value"])
        )

    sorted_keys = {
        sec: dict(sorted(vals.items()))
        for sec, vals in sorted(reg_keys.items())
    }

    reg_lines = [
        "WINE REGISTRY Version 2",
        ";; All keys relative to REGISTRY\\Machine",
        "",
        "#arch=win64",
        "",
    ]
    for sec, vals in sorted_keys.items():
        reg_lines.append(f"[{sec}]")
        for k, v in vals.items():
            reg_lines.append(f"{k}={v}")
        reg_lines.append("")

    with open(os.path.join(out_dir, "system.reg"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(reg_lines))

    system_json = {
        "version": "2",
        "location": "REGISTRY\\\\Machine",
        "arch": "win64",
        "keys": sorted_keys,
    }
    with open(os.path.join(out_dir, "system.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(system_json, f, separators=(",", ":"))
        f.write("\n")

    ista_gui = os.path.join(program_files, "BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/ISTAGUI.exe")
    if not os.path.isfile(ista_gui):
        raise RuntimeError(f"Expected ISTAGUI.exe missing after extraction: {ista_gui}")
    print("Native Linux ISTA extraction complete.", flush=True)
    PY

    runHook postInstall
  '';

  meta = {
    description = "Native Linux extraction of BMW ISTA+ ${version} application and SQLite databases";
    license = lib.licenses.unfreeRedistributable;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
