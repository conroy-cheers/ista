{
  lib,
  fetchtorrent,
  msitools,
  python3,
  runCommand,
  stdenvNoCC,
}:
let
  version = "1.0.1";
  msiFileName = "BMW_Advanced_Tools_${version}.msi";
  msiHash = "sha256-gsYgNWvND+hTUCp4MAvLpnnFl+JwMjlrPYxB4M7jCME=";

  torrentBundle =
    (fetchtorrent {
      name = "bmw-standard-tools-${version}-torrent";
      url = "magnet:?xt=urn:btih:12565C21E10B856A42132811A2D6DCFC6F80511F&tr=http%3A%2F%2Fbt.t-ru.org%2Fann%3Fmagnet&dn=BMW%20Advanced%20Tools%201.0.1%20%5B2024%5D";
      hash = "sha256-S1svUpohWcWFWo0Lpmno1N6143hkGVGnwuKVPjUOoCE=";
      backend = "transmission";
      flatten = true;
      postFetch = ''
        required_names=(
          ${lib.escapeShellArg msiFileName}
        )
        validation_failed=0

        for name in "''${required_names[@]}"; do
          if [ ! -f "$out/$name" ]; then
            echo "error: torrent did not contain required source: $name" >&2
            validation_failed=1
          fi
        done

        shopt -s dotglob nullglob
        for path in "$out"/*; do
          keep=0
          for name in "''${required_names[@]}"; do
            if [ "$path" = "$out/$name" ]; then
              keep=1
              break
            fi
          done
          if [ "$keep" -eq 0 ]; then
            rm -rf -- "$path"
          fi
        done

        if [ "$(find "$out" -mindepth 1 -maxdepth 1 | wc -l)" -ne "''${#required_names[@]}" ]; then
          echo "error: torrent pruning did not produce the expected source set" >&2
          validation_failed=1
        fi
        if [ "$validation_failed" -ne 0 ]; then
          touch "$out/.source-validation-failed"
        fi
      '';
      meta = {
        description = "Pruned private source bundle for BMW Standard Tools (BMW Advanced Tools ${version})";
        license = lib.licenses.unfreeRedistributable;
        hydraPlatforms = [ ];
      };
    }).overrideAttrs
      (_: {
        pname = "bmw-standard-tools-torrent";
        inherit version;
        allowSubstitutes = false;
        preferLocalBuild = true;
      });

  msiFile =
    runCommand msiFileName
      {
        outputHash = msiHash;
        outputHashAlgo = null;
        outputHashMode = "flat";
        allowSubstitutes = false;
        preferLocalBuild = true;
      }
      ''
        cp -- ${lib.escapeShellArg "${torrentBundle}/${msiFileName}"} "$out"
      '';

  extracted = stdenvNoCC.mkDerivation {
    pname = "bmw-standard-tools-extracted";
    inherit version;

    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;

    allowSubstitutes = false;
    preferLocalBuild = true;

    nativeBuildInputs = [
      msitools
      python3
    ];

    installPhase = ''
      runHook preInstall

      mkdir -p "$out/drive_c"

      echo "Extracting ${msiFileName} natively..."
      msiextract -C "$out/drive_c" ${lib.escapeShellArg "${msiFile}"} >/dev/null

      python3 - \
        ${lib.escapeShellArg "${msiFile}"} \
        "$out" <<'PY'
      import collections
      import json
      import os
      import re
      import subprocess
      import sys

      msi_path, out_dir = sys.argv[1:3]
      drive_c = os.path.join(out_dir, "drive_c")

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

      dir_table = {
          r["Directory"]: (r["Directory_Parent"], r["DefaultDir"])
          for r in export_msi_table("Directory")
      }

      def resolve_win_dir(dir_id):
          if not dir_id or dir_id not in dir_table:
              return None
          if dir_id in ("TARGETDIR", "INSTALLDIR"):
              return "C:\\"
          parent, default = dir_table[dir_id]
          base = resolve_win_dir(parent)
          if base is None:
              return None
          target = default.split(":")[0]
          if "|" in target:
              target = target.split("|", 1)[1]
          if target in ("", "."):
              return base
          return base.rstrip("\\") + "\\" + target + "\\"

      comp_dir = {
          r["Component"]: r["Directory_"]
          for r in export_msi_table("Component")
      }

      file_paths = {}
      for r in export_msi_table("File"):
          fname = r["FileName"]
          if "|" in fname:
              fname = fname.split("|", 1)[1]
          d = resolve_win_dir(comp_dir.get(r["Component_"]))
          if d is not None:
              file_paths[r["File"]] = d.rstrip("\\") + "\\" + fname

      token_re = re.compile(r"\[([^\]]+)\]")

      def expand_msi_value(val):
          def repl(match):
              tok = match.group(1)
              if tok.startswith("#"):
                  fid = tok[1:]
                  if fid not in file_paths:
                      raise RuntimeError(f"Unresolved MSI file token: {match.group(0)}")
                  return file_paths[fid]
              if tok in dir_table:
                  resolved = resolve_win_dir(tok)
                  if resolved is None:
                      raise RuntimeError(f"Unresolved MSI directory token: {match.group(0)}")
                  return resolved
              if tok == "~":
                  return "[~]"
              raise RuntimeError(f"Unexpected MSI token: {match.group(0)}")
          return token_re.sub(repl, val)

      def quote_reg_str(value):
          escaped = value.replace("\\", "\\\\").replace('"', '\\"')
          return f'"{escaped}"'

      def format_reg_value(raw_val):
          if raw_val.startswith("#") and not raw_val.startswith("##") and not raw_val.startswith("#%") and not raw_val.startswith("#x"):
              num = int(raw_val[1:])
              return f"dword:{num:08x}"
          return quote_reg_str(expand_msi_value(raw_val))

      def normalize_reg_key(key):
          if key.upper().startswith("SOFTWARE\\"):
              key = "Software\\" + key[len("SOFTWARE\\"):]
          elif key.upper() == "SOFTWARE":
              key = "Software"
          return key.replace("\\", "\\\\")

      system_keys = collections.defaultdict(dict)
      user_keys = collections.defaultdict(dict)

      for row in export_msi_table("Registry"):
          root_id = int(row["Root"])
          key = row["Key"]
          name = row["Name"]
          val = row["Value"]

          if root_id == 0:
              # HKEY_CLASSES_ROOT: materialize for both native and 32-bit WoW64 views.
              sections = [
                  normalize_reg_key("Software\\Classes\\" + key),
                  normalize_reg_key("Software\\Wow6432Node\\Classes\\" + key),
              ]
              target = system_keys
          elif root_id == 1:
              sections = [normalize_reg_key(key)]
              target = user_keys
          elif root_id == 2:
              sections = [normalize_reg_key(key)]
              target = system_keys
          else:
              raise RuntimeError(f"Unexpected MSI Registry Root={root_id}: {row}")

          for section in sections:
              # Ensure key exists even for WiX sentinel rows (Name == "*" with empty value).
              target[section]
              if name == "*" and val == "":
                  continue
              reg_name = "@" if name == "" else quote_reg_str(name)
              target[section][reg_name] = format_reg_value(val)

      env_section = "System\\\\ControlSet001\\\\Control\\\\Session Manager\\\\Environment"
      for row in export_msi_table("Environment"):
          clean_name = row["Name"].lstrip("=-*+")
          expanded = expand_msi_value(row["Value"])
          if clean_name.upper() == "PATH":
              expanded = expanded.replace("[~];", "C:\\windows\\system32;C:\\windows;C:\\windows\\system32\\wbem;")
          system_keys[env_section][quote_reg_str(clean_name)] = quote_reg_str(expanded.rstrip("\\"))

      def write_reg(basename, location, keys_dict):
          sorted_keys = {
              sec: dict(sorted(vals.items()))
              for sec, vals in sorted(keys_dict.items())
          }
          lines = [
              "WINE REGISTRY Version 2",
              f";; All keys relative to {location.replace('\\\\', '\\')}",
              "",
              "#arch=win64",
              "",
          ]
          for sec, vals in sorted_keys.items():
              lines.append(f"[{sec}]")
              for k, v in vals.items():
                  lines.append(f"{k}={v}")
              lines.append("")
          with open(os.path.join(out_dir, f"{basename}.reg"), "w", encoding="utf-8", newline="\n") as f:
              f.write("\n".join(lines))
          payload = {
              "version": "2",
              "location": location,
              "arch": "win64",
              "keys": sorted_keys,
          }
          with open(os.path.join(out_dir, f"{basename}.json"), "w", encoding="utf-8", newline="\n") as f:
              json.dump(payload, f, separators=(",", ":"))
              f.write("\n")

      write_reg("system", "REGISTRY\\\\Machine", system_keys)
      write_reg("user", "REGISTRY\\\\User\\\\S-1-5-21-0-0-0-1000", user_keys)

      expected_exes = [
          "NCSEXPER/BIN/NCSEXPER.exe",
          "NCSEXPER/NCS_Dummy/NcsDummy.exe",
          "EC-APPS/INPA/BIN/INPALOAD.exe",
          "EDIABAS/Bin/Tool32.exe",
          "EC-APPS/NFS/BIN/winkfpt.exe",
          "EC-APPS/BMWCodingTool/BMW Coding Tool.exe",
          "EC-APPS/FindECU/FindECU.exe",
          "EDIABAS/Bin/Bluetooth Activation Tool.exe",
      ]
      for rel in expected_exes:
          full = os.path.join(drive_c, rel)
          if not os.path.isfile(full):
              raise RuntimeError(f"Expected executable missing after MSI extraction: {full}")

      print(f"Extracted BMW Standard Tools ({len(expected_exes)} tools verified).", flush=True)
      PY

      runHook postInstall
    '';

    meta = {
      description = "Native Linux extraction of BMW Standard Tools (BMW Advanced Tools ${version})";
      license = lib.licenses.unfreeRedistributable;
      platforms = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      hydraPlatforms = [ ];
    };
  };

  ncsexper =
    runCommand "bmw-standard-tools-ncsexper-${version}"
      {
        pname = "bmw-standard-tools-ncsexper";
        inherit version;
        allowSubstitutes = false;
        preferLocalBuild = true;
        meta = {
          description = "Extracted NCS Expert and NCS Dummy binaries from BMW Standard Tools ${version}";
          license = lib.licenses.unfreeRedistributable;
          platforms = [
            "x86_64-linux"
            "aarch64-linux"
          ];
          hydraPlatforms = [ ];
        };
      }
      ''
        mkdir -p "$out/NCSEXPER"
        cp -a ${lib.escapeShellArg "${extracted}/drive_c/NCSEXPER/BIN"} "$out/NCSEXPER/BIN"
        cp -a ${lib.escapeShellArg "${extracted}/drive_c/NCSEXPER/NCS_Dummy"} "$out/NCSEXPER/NCS_Dummy"
        cp -a ${lib.escapeShellArg "${extracted}/drive_c/NCSEXPER/CFGDAT"} "$out/NCSEXPER/CFGDAT"
        cp -a ${lib.escapeShellArg "${extracted}/drive_c/NCSEXPER/PFL"} "$out/NCSEXPER/PFL"
        ln -s NCSEXPER/BIN/NCSEXPER.exe "$out/NCSEXPER.exe"
        ln -s NCSEXPER/NCS_Dummy/NcsDummy.exe "$out/NcsDummy.exe"
      '';
in
{
  inherit
    version
    torrentBundle
    msiFile
    extracted
    ncsexper
    ;
}
