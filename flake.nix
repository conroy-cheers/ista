{
  description = "Nix flake packaging BMW ISTA+ 4.59.40 under Wine with nix-overlayfs";

  inputs.nix-overlayfs.url = "github:conroy-cheers/nix-overlayfs";

  outputs =
    {
      self,
      nix-overlayfs,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nix-overlayfs.inputs.nixpkgs.lib.genAttrs systems;

      unfreeNames = [
        "bmw-ista-app-slim"
        "bmw-ista-extracted"
        "bmw-ista-streamdb-transcoded"
        "bmw-ista-sqlitedbs-dwarfs"
        "bmw-ista-standalone-overlay"
        "bmw-ista-torrent"
        "bmw-standard-tools-torrent"
        "bmw-standard-tools-extracted"
        "bmw-standard-tools-ncsexper"
        "BMW_Advanced_Tools_1.0.1.msi"
        "corefonts"
        "BMW_ISTA+4.59.40_Standalone.exe"
        "BMW_Group_ISTA.7z"
        "BMW_Group_ISTA-FILES.7z"
      ];

      mkSystemOutputs =
        system:
        let
          isAarch64 = system == "aarch64-linux";
          pkgs = import nix-overlayfs.inputs.nixpkgs {
            inherit system;
            overlays = [ nix-overlayfs.overlays.default ];
            config.allowUnfreePredicate = pkg: builtins.elem (pkg.pname or (pkg.name or "")) unfreeNames;
          };
          packageSet = pkgs.nix-overlayfs;

          wine = import ./nix/runtime/wine.nix {
            inherit pkgs packageSet isAarch64;
          };
          runtime = import ./nix/runtime {
            inherit
              pkgs
              nix-overlayfs
              packageSet
              wine
              isAarch64
              ;
          };

          ista = pkgs.callPackage ./nix/ista {
            inherit (runtime) overlayfsLib modules;
          };
          standardTools = pkgs.callPackage ./nix/standard-tools.nix { };
          tests = import ./nix/tests.nix {
            inherit pkgs ista;
          };
        in
        {
          packages = {
            default = ista;
            bmw-ista = ista;
            bmw-ista-direct-enet = ista.directEnetPackage;
            bmw-ista-kdcan = ista.kdcanPackage;
            bmw-standard-tools = standardTools.extracted;
            bmw-standard-tools-ncsexper = standardTools.ncsexper;
            ista-wine = runtime.wine;
            enet-vcan-client = tests.enetVcanClient;
            enet-vcan-simulator = tests.enetVcanSimulator;
            test-ista-core-diagnostics = tests.coreDiagnosticsTest;
            test-kdcan = tests.kdcanTest;
            benchmark-ista-performance = tests.performanceBenchmark;
          };

          apps = {
            default = {
              type = "app";
              program = "${ista}/bin/bmw-ista";
            };
            direct-enet = {
              type = "app";
              program = "${ista.directEnetPackage}/bin/bmw-ista-direct-enet";
            };
            kdcan = {
              type = "app";
              program = "${ista.kdcanPackage}/bin/bmw-ista-kdcan";
            };
            enet-vcan-client = {
              type = "app";
              program = "${tests.enetVcanClient}/bin/enet-vcan-client";
            };
            enet-vcan-simulator = {
              type = "app";
              program = "${tests.enetVcanSimulator}/bin/enet-vcan-simulator";
            };
            test-ista-core-diagnostics = {
              type = "app";
              program = "${tests.coreDiagnosticsTest}/bin/test-ista-core-diagnostics";
            };
            test-kdcan = {
              type = "app";
              program = "${tests.kdcanTest}/bin/test-kdcan";
            };
            benchmark-performance = {
              type = "app";
              program = "${tests.performanceBenchmark}/bin/benchmark-ista-performance";
            };
          };

          checks = {
            bmw-ista = ista;
            enet-vcan-simulator = tests.enetVcanSimulatorCheck;
          };

          formatter = pkgs.writeShellApplication {
            name = "ista-nixfmt";
            runtimeInputs = [
              pkgs.findutils
              pkgs.nixfmt
            ];
            text = ''
              if [ "$#" -eq 0 ]; then
                set -- .
              fi

              for path in "$@"; do
                if [ -d "$path" ]; then
                  find "$path" -type f -name '*.nix' -print0
                elif [ -f "$path" ]; then
                  printf '%s\0' "$path"
                fi
              done | xargs -0 --no-run-if-empty nixfmt
            '';
          };

          devShells.default = pkgs.mkShellNoCC {
            packages = [
              pkgs.can-utils
              pkgs.imagemagick
              pkgs.iproute2
              pkgs.python3
              pkgs.xdotool
              pkgs.xorg-server
            ];
          };
        };

      perSystem = forAllSystems mkSystemOutputs;
    in
    {
      packages = forAllSystems (system: perSystem.${system}.packages);
      apps = forAllSystems (system: perSystem.${system}.apps);
      checks = forAllSystems (system: perSystem.${system}.checks);
      formatter = forAllSystems (system: perSystem.${system}.formatter);
      devShells = forAllSystems (system: perSystem.${system}.devShells);
    };
}
