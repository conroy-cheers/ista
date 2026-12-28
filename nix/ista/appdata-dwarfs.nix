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
  pname = "bmw-ista-appdata-dwarfs";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  preferLocalBuild = true;

  nativeBuildInputs = [ dwarfs ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out" stage-appdata

    # Ecu (1.7 GiB), Testmodule (1.5 GiB) and IDESModule (478 MiB).
    for tree in Ecu Testmodule IDESModule; do
      cp -a --reflink=auto \
        "${extractedApp}/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/$tree" \
        "stage-appdata/$tree"
    done

    mkdwarfs \
      -i "$PWD/stage-appdata" \
      -o "$out/appdata.dwarfs" \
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

    dwarfsck "$out/appdata.dwarfs"

    runHook postInstall
  '';

  meta = {
    description = "DwarFS-compressed Ecu, Testmodule and IDESModule trees for BMW ISTA+ ${version}";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
