{
  lib,
  stdenvNoCC,
  extractedApp,
  version,
}:
stdenvNoCC.mkDerivation {
  pname = "bmw-ista-app-slim";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  preferLocalBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"

    ista_rel="drive_c/Program Files/BMW/ISPI/TRIC/ISTA"
    src_ista="${extractedApp}/$ista_rel"

    # Copy top-level prefix files (system.reg, system.json) and ProgramData.
    cp -a ${lib.escapeShellArg "${extractedApp}/system.reg"} "$out/system.reg"
    cp -a ${lib.escapeShellArg "${extractedApp}/system.json"} "$out/system.json"
    mkdir -p "$out/drive_c/ProgramData" "$out/drive_c/Program Files/BMW"
    cp -a --reflink=auto ${lib.escapeShellArg "${extractedApp}/drive_c/ProgramData/BMW"} "$out/drive_c/ProgramData/BMW"

    # Copy Program Files/BMW/ISPI/TRIC (including ISTAProtocolViewer, Tools, etc.),
    # handling ISTA/ subdirectories selectively:
    # - Prune PSdZ/ (8.8 GiB programming-only data; leave empty stub dir)
    # - Leave Ecu/, Testmodule/, IDESModule/ to the DwarFS image (appdata-dwarfs.nix)
    # - Keep TesterGui/, Ediabas/, Help/, KMMdaten/, wkhtmltopdf/, etc. unpacked
    mkdir -p "$out/drive_c/Program Files/BMW/ISPI/TRIC"
    for entry in ${lib.escapeShellArg "${extractedApp}/drive_c/Program Files/BMW/ISPI/TRIC"}/*; do
      base="$(basename "$entry")"
      if [ "$base" != "ISTA" ]; then
        cp -a --reflink=auto "$entry" "$out/drive_c/Program Files/BMW/ISPI/TRIC/$base"
      fi
    done

    mkdir -p "$out/$ista_rel"
    for entry in "$src_ista"/*; do
      base="$(basename "$entry")"
      case "$base" in
        PSdZ)
          # Diagnostic-only package: prune 8.8 GiB PSdZ programming payload,
          # keeping empty stub directory so path checks do not fail.
          mkdir -p "$out/$ista_rel/PSdZ/data/psdzdata"
          ;;
        Ecu|Testmodule|IDESModule)
          # Large read-only trees are mounted from DwarFS; keep empty mountpoints.
          mkdir -p "$out/$ista_rel/$base"
          ;;
        *)
          cp -a --reflink=auto "$entry" "$out/$ista_rel/$base"
          ;;
      esac
    done

    # Ensure SQLiteDBs mountpoint exists.
    mkdir -p "$out/$ista_rel/SQLiteDBs"

    runHook postInstall
  '';

  meta = {
    description = "Slim diagnostic-only BMW ISTA+ ${version} prefix (PSdZ pruned, Ecu/Testmodule/IDESModule packed separately)";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
