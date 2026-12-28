{
  lib,
  stdenvNoCC,
  dwarfs,
  sqlitedbsRaw,
  # Directories whose *.sqlite files replace the same-named raw databases.
  overrides ? [ ],
  version,
  blockSizeBits ? 20,
  zstdLevel ? 15,
  lookbackBlocks ? 4,
  memoryLimit ? "4G",
}:
stdenvNoCC.mkDerivation {
  pname = "bmw-ista-sqlitedbs-dwarfs";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  preferLocalBuild = true;

  nativeBuildInputs = [ dwarfs ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"

    mkdir stage-dbs
    for f in ${lib.escapeShellArg "${sqlitedbsRaw}"}/*; do
      source="$f"
      for override in ${lib.escapeShellArgs (map toString overrides)}; do
        if [ -e "$override/$(basename "$f")" ]; then
          source="$override/$(basename "$f")"
        fi
      done
      cp --reflink=auto "$source" "stage-dbs/$(basename "$f")"
    done

    mkdwarfs \
      -i "$PWD/stage-dbs" \
      -o "$out/sqlitedbs.dwarfs" \
      -f \
      -S ${toString blockSizeBits} \
      -B ${toString lookbackBlocks} \
      -L ${lib.escapeShellArg memoryLimit} \
      -N "''${NIX_BUILD_CORES:-4}" \
      --order=path \
      --categorize=incompressible \
      --incompressible-fragments \
      --incompressible-ratio=0.96 \
      -C zstd:level=${toString zstdLevel} \
      -C incompressible::null \
      --set-owner=0 \
      --set-group=0 \
      --set-time=0 \
      --no-create-timestamp \
      --no-history \
      --no-progress \
      --log-level=info

    dwarfsck "$out/sqlitedbs.dwarfs"

    runHook postInstall
  '';

  passthru = {
    format = "dwarfs";
    inherit
      blockSizeBits
      zstdLevel
      lookbackBlocks
      ;
  };

  meta = {
    description = "DwarFS-compressed SQLite databases for BMW ISTA+ ${version}";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
