{
  runCommand,
  winePatches,
  rawPackage,
  version,
}:
let
  releasePath = "drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release";
  ediabasLibPath = "drive_c/Program Files/BMW/ISPI/TRIC/ISTA/EdiabasLib";

  # BMW's EDIABAS 7.7 no longer includes the STD:OBD (K+DCAN) interface driver.
  # The ISTA distribution carries a dormant 64-bit EdiabasLib, an open-source
  # EDIABAS replacement that still has one, preconfigured for STD:OBD on COM3.
  # Selecting it only requires ISTA to resolve api64.dll from that directory.
  prefix =
    runCommand "bmw-ista-kdcan-prefix-${version}"
      {
        pname = "bmw-ista-kdcan-prefix";
        inherit version;
      }
      ''
        ediabaslib="${rawPackage.basePackage}/${ediabasLibPath}"
        test -f "$ediabaslib/Api64.dll"
        grep -q '<add key="Interface" value="STD:OBD" />' "$ediabaslib/EdiabasLib.config"
        grep -q '<add key="ObdComPort" value="COM3" />' "$ediabaslib/EdiabasLib.config"

        # ISTAGUI hands this setting on to the service and operation processes.
        source="${winePatches.basePackage}/${releasePath}/ISTAGUI.exe.config"
        destination="$out/${releasePath}/ISTAGUI.exe.config"
        mkdir -p "$(dirname "$destination")"
        substitute "$source" "$destination" --replace-fail \
          'key="BMW.Rheingold.ISTAGUI.BinPathModifications" value="..\..\..\Ediabas\BIN"' \
          'key="BMW.Rheingold.ISTAGUI.BinPathModifications" value="..\..\..\EdiabasLib"'
        chmod 0444 "$destination"
      '';
in
runCommand "bmw-ista-kdcan-layer-${version}"
  {
    passthru = {
      basePackage = prefix;
      overlayDependencies = [ ];
      runtimeEnvVars = { };
      isSparsePrefixOverlay = true;
    };
  }
  ''
    mkdir -p "$out"
    ln -s ${prefix} "$out/basePackage"
  ''
