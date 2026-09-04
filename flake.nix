{
  description = "Private nix-overlayfs package for BMW ISTA+ 4.59.40";

  # Runtime packaging follows the published nix-overlayfs input. The lock file
  # selects the exact revision validated with this ISTA package.
  inputs.nix-overlayfs.url = "github:conroy-cheers/nix-overlayfs";
  # Runtime wrapper work must not invalidate the 182 GiB installed prefix.
  # Build component layers against the exact clean revision that produced it.
  inputs.nix-overlayfs-build.url = "github:conroy-cheers/nix-overlayfs/e44f9169a565d01bfd8fdc0542255fe6c36b9b0f";

  outputs =
    {
      self,
      nix-overlayfs,
      nix-overlayfs-build,
    }:
    let
      system = "x86_64-linux";
      pkgs = import nix-overlayfs.inputs.nixpkgs {
        inherit system;
        overlays = [ nix-overlayfs.overlays.default ];
        config.allowUnfreePredicate =
          pkg:
          builtins.elem (pkg.pname or (pkg.name or "")) [
            "bmw-ista-standalone-overlay"
            "bmw-ista-torrent"
            "corefonts"
            "BMW_ISTA+4.59.40_Standalone.exe"
            "BMW_Group_ISTA.7z"
            "BMW_Group_ISTA-FILES.7z"
          ];
      };
      packageSet = pkgs.nix-overlayfs;
      buildPkgs = import nix-overlayfs-build.inputs.nixpkgs {
        inherit system;
        overlays = [ nix-overlayfs-build.overlays.default ];
        config.allowUnfreePredicate = pkgs.config.allowUnfreePredicate;
      };
      buildPackageSet = buildPkgs.nix-overlayfs;
      # Wine 11.10 made cross-apartment IContextCallback calls functional, but
      # Wine still lacks proxy/stub support for the WMI interfaces returned by
      # .NET Framework's System.Management helper. Keep the compatibility
      # fallback local to ISTA while retaining the rest of current Wine.
      istaWine = pkgs.wineWow64Packages.unstableFull.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ./patches/wine-dotnet-context-callback-fallback.patch
        ];
      });
      runtimeModules = packageSet.moduleScopes.makeNativeModules {
        wine = istaWine;
        windowsArch = "wow64";
        id = "native-wow64-ista";
      };
      # Instantiate every derivation in the installed-prefix pipeline with the
      # frozen package set. Runtime wrappers still use the current overlayfs
      # library and modules passed below, but updating them cannot perturb the
      # 182 GiB installation derivation through ambient pkgs dependencies.
      ista = buildPkgs.callPackage ./package.nix {
        overlayfsLib = packageSet.lib;
        modules = runtimeModules;
        buildOverlayfsLib = buildPackageSet.lib;
        buildModules = buildPackageSet.moduleScopes.nativeModules;
      };
      enetVcanSimulator = pkgs.writeShellApplication {
        name = "enet-vcan-simulator";
        runtimeInputs = [ pkgs.python3 ];
        text = ''
          exec python3 ${./tests/enet-vcan-simulator.py} \
            --vehicle-fixture ${./tests/fixtures/f30-core-diagnosis.json} "$@"
        '';
      };
      enetVcanClient = pkgs.writeShellApplication {
        name = "enet-vcan-client";
        runtimeInputs = [ pkgs.python3 ];
        text = ''
          exec python3 ${./tests/enet-vcan-client.py} "$@"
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
          exec bash ${./scripts/test-ista-core-diagnostics.sh} "$@"
        '';
      };
      performanceBenchmark = pkgs.writeShellApplication {
        name = "benchmark-ista-performance";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          export ISTA_CORE_DIAGNOSTICS_TEST=${coreDiagnosticsTest}/bin/test-ista-core-diagnostics
          export ISTA_OPTIMIZED_EXECUTABLE=${ista.directEnetPackage}/bin/bmw-ista-direct-enet
          export ISTA_UNOPTIMIZED_EXECUTABLE=${ista.unoptimizedDirectEnetPackage}/bin/bmw-ista-direct-enet-unoptimized
          exec bash ${./scripts/benchmark-ista-performance.sh} "$@"
        '';
      };
    in
    {
      packages.${system} = {
        default = ista;
        bmw-ista = ista;
        bmw-ista-torrent = ista.torrentBundle;
        bmw-ista-sources = ista.installerBundle;
        bmw-ista-dotnet48-runtime = ista.dotnet48Runtime;
        bmw-ista-installed = ista.rawInstalledPrefix;
        bmw-ista-wine-patches = ista.winePatches;
        bmw-ista-performance-layer = ista.performanceLayer;
        bmw-ista-direct-enet = ista.directEnetPackage;
        bmw-ista-direct-enet-unoptimized = ista.unoptimizedDirectEnetPackage;
        enet-vcan-client = enetVcanClient;
        enet-vcan-simulator = enetVcanSimulator;
        test-ista-core-diagnostics = coreDiagnosticsTest;
        benchmark-ista-performance = performanceBenchmark;
      };

      apps.${system} = {
        default = {
          type = "app";
          program = "${ista}/bin/bmw-ista";
        };
        enet-vcan-client = {
          type = "app";
          program = "${enetVcanClient}/bin/enet-vcan-client";
        };
        enet-vcan-simulator = {
          type = "app";
          program = "${enetVcanSimulator}/bin/enet-vcan-simulator";
        };
        test-ista-core-diagnostics = {
          type = "app";
          program = "${coreDiagnosticsTest}/bin/test-ista-core-diagnostics";
        };
        direct-enet = {
          type = "app";
          program = "${ista.directEnetPackage}/bin/bmw-ista-direct-enet";
        };
        benchmark-performance = {
          type = "app";
          program = "${performanceBenchmark}/bin/benchmark-ista-performance";
        };
      };

      checks.${system} = {
        bmw-ista = ista;
        enet-vcan-simulator =
          pkgs.runCommand "enet-vcan-simulator-tests" { nativeBuildInputs = [ pkgs.python3 ]; }
            ''
              ISTA_SIMULATOR_SOURCE=${./tests/enet-vcan-simulator.py} \
                ISTA_SIMULATOR_FIXTURE=${./tests/fixtures/f30-core-diagnosis.json} \
                python3 ${./tests/test_enet_vcan_simulator.py}
              touch $out
            '';
      };

      formatter.${system} = pkgs.writeShellApplication {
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
              # Do not follow the flake input symlink into the Nix store.
              find "$path" -type f -name '*.nix' -print0
            elif [ -f "$path" ]; then
              printf '%s\0' "$path"
            fi
          done | xargs -0 --no-run-if-empty nixfmt
        '';
      };

      devShells.${system}.default = pkgs.mkShellNoCC {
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
}
