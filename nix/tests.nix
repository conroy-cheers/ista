{
  pkgs,
  ista,
}:
let
  enetVcanSimulator = pkgs.writeShellApplication {
    name = "enet-vcan-simulator";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${../tests/enet-vcan-simulator.py} \
        --vehicle-fixture ${../tests/fixtures/f30-core-diagnosis.json} "$@"
    '';
  };

  enetVcanClient = pkgs.writeShellApplication {
    name = "enet-vcan-client";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${../tests/enet-vcan-client.py} "$@"
    '';
  };

  coreDiagnosticsTest = pkgs.writeShellApplication {
    name = "test-ista-core-diagnostics";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.imagemagick
      pkgs.iproute2
      pkgs.jq
      pkgs.openbox
      pkgs.procps
      pkgs.ripgrep
      pkgs.tesseract
      pkgs.util-linux
      pkgs.xdpyinfo
      pkgs.xdotool
      pkgs.xorg-server
    ];
    text = ''
      export ISTA_EXECUTABLE="''${ISTA_EXECUTABLE:-${ista}/bin/bmw-ista}"
      export ISTA_DIRECT_ENET_EXECUTABLE="''${ISTA_DIRECT_ENET_EXECUTABLE:-${ista.directEnetPackage}/bin/bmw-ista-direct-enet}"
      export ISTA_SIMULATOR="''${ISTA_SIMULATOR:-${enetVcanSimulator}/bin/enet-vcan-simulator}"
      export ISTA_WINESERVER="''${ISTA_WINESERVER:-${builtins.dirOf ista.passthru.launchProgram}/wineserver}"
      exec bash ${../scripts/test-ista-core-diagnostics.sh} "$@"
    '';
  };

  performanceBenchmark = pkgs.writeShellApplication {
    name = "benchmark-ista-performance";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      export ISTA_CORE_DIAGNOSTICS_TEST=${coreDiagnosticsTest}/bin/test-ista-core-diagnostics
      export ISTA_OPTIMIZED_EXECUTABLE=${ista.directEnetPackage}/bin/bmw-ista-direct-enet
      export ISTA_UNOPTIMIZED_EXECUTABLE=${ista.unoptimizedDirectEnetPackage}/bin/bmw-ista-direct-enet-unoptimized
      exec bash ${../scripts/benchmark-ista-performance.sh} "$@"
    '';
  };

  enetVcanSimulatorCheck =
    pkgs.runCommand "enet-vcan-simulator-tests" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        ISTA_SIMULATOR_SOURCE=${../tests/enet-vcan-simulator.py} \
          ISTA_SIMULATOR_FIXTURE=${../tests/fixtures/f30-core-diagnosis.json} \
          python3 ${../tests/test_enet_vcan_simulator.py}
        touch $out
      '';
in
{
  inherit
    enetVcanSimulator
    enetVcanClient
    coreDiagnosticsTest
    performanceBenchmark
    enetVcanSimulatorCheck
    ;
}
