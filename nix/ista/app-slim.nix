{
  lib,
  stdenvNoCC,
  dwarfs,
  extractedApp,
  version,
  blockSizeBits ? 20,
  zstdLevel ? 15,
}:
stdenvNoCC.mkDerivation {
  pname = "bmw-ista-app-slim";
  inherit version;

  outputs = [
    "out"
    "appdata"
  ];

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  allowSubstitutes = false;
  preferLocalBuild = true;

  nativeBuildInputs = [ dwarfs ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out" "$appdata" stage-appdata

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
    # - Pack Ecu/ (1.7 GiB), Testmodule/ (1.5 GiB), IDESModule/ (478 MiB) into DwarFS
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
          # Pack large read-only diagnostic trees into DwarFS; keep empty mountpoint.
          mkdir -p "$out/$ista_rel/$base"
          cp -a --reflink=auto "$entry" "stage-appdata/$base"
          ;;
        *)
          cp -a --reflink=auto "$entry" "$out/$ista_rel/$base"
          ;;
      esac
    done

    # Ensure SQLiteDBs mountpoint exists.
    mkdir -p "$out/$ista_rel/SQLiteDBs"

    mkdwarfs \
      -i "$PWD/stage-appdata" \
      -o "$appdata/appdata.dwarfs" \
      -f \
      -S ${toString blockSizeBits} \
      -L 2G \
      -N "''${NIX_BUILD_CORES:-4}" \
      --order=path \
      -C zstd:level=${toString zstdLevel} \
      --set-owner=0 \
      --set-group=0 \
      --set-time=0 \
      --no-create-timestamp \
      --no-history \
      --no-progress \
      --log-level=info

    dwarfsck "$appdata/appdata.dwarfs"

    runHook postInstall
  '';

  meta = {
    description = "Slim diagnostic-only BMW ISTA+ ${version} prefix (PSdZ pruned, Ecu/Testmodule/IDESModule in DwarFS)";
    license = lib.licenses.unfreeRedistributable;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
