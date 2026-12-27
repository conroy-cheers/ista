{
  lib,
  stdenvNoCC,
  dwarfs,
  sqlitedbsRaw,
  streamdbOverride ? null,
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

  allowSubstitutes = false;
  preferLocalBuild = true;

  nativeBuildInputs = [ dwarfs ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"

    ${
      if streamdbOverride != null then
        ''
          mkdir -p stage-dbs
          for f in ${lib.escapeShellArg "${sqlitedbsRaw}"}/*; do
            base="$(basename "$f")"
            if [ "$base" = "streamdataprimitive_OTHER.sqlite" ]; then
              cp --reflink=auto ${lib.escapeShellArg "${streamdbOverride}/streamdataprimitive_OTHER.sqlite"} "stage-dbs/$base"
            else
              cp --reflink=auto "$f" "stage-dbs/$base"
            fi
          done
          input_dir="$PWD/stage-dbs"
        ''
      else
        ''
          input_dir=${lib.escapeShellArg "${sqlitedbsRaw}"}
        ''
    }

    mkdwarfs \
      -i "$input_dir" \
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
    license = lib.licenses.unfreeRedistributable;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
