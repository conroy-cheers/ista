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
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nix-overlayfs.inputs.nixpkgs.lib.genAttrs systems;
      mkSystemOutputs =
        system:
        let
          isAarch64 = system == "aarch64-linux";
          pkgs = import nix-overlayfs.inputs.nixpkgs {
            inherit system;
            overlays = [ nix-overlayfs.overlays.default ];
            config.allowUnfreePredicate =
              pkg:
              builtins.elem (pkg.pname or (pkg.name or "")) [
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
          };
          packageSet = pkgs.nix-overlayfs;
          buildPkgs =
            if isAarch64 then
              pkgs
            else
              import nix-overlayfs-build.inputs.nixpkgs {
                inherit system;
                overlays = [ nix-overlayfs-build.overlays.default ];
                config.allowUnfreePredicate = pkgs.config.allowUnfreePredicate;
              };
          buildPackageSet = buildPkgs.nix-overlayfs;

          # Use Wine 12.0-rc3 on both architectures with debug info disabled
          # (-g0 / CROSSDEBUG=none) and our minimal ISTA/ARM64EC patchset (none
          # of the 3 fixes are upstream in 12.0-rc3 yet).
          # On aarch64-linux: install FEX WoA DLLs and the opportunistic Aurora
          # 4 KiB user4k-exec launcher directly in postInstall (one derivation,
          # no duplicate baseWine closure copy and no DWARF / toolchain leaks).
          wine12Version = "12.0-rc3";
          wine12Src = pkgs.fetchurl {
            url = "https://dl.winehq.org/wine/source/12.0/wine-${wine12Version}.tar.xz";
            hash = "sha256-mejGEa1pzuq8YoYtm+pLEei4HY48P53N9QMxHf07YOU=";
          };

          istaWineX86_64 = pkgs.wineWow64Packages.unstableFull.overrideAttrs (old: {
            version = wine12Version;
            src = wine12Src;
            patches = [ ./patches/wine-dotnet-context-callback-fallback.patch ];
            env = (old.env or { }) // {
              NIX_CFLAGS_COMPILE = "-O2 -g0";
              CFLAGS = "-O2 -g0";
              CROSSCFLAGS = "-O2 -g0";
              CROSSDEBUG = "none";
            };
          });

          istaWineAarch64 =
            let
              fexWineDlls = pkgs.callPackage ./fex-wine-dlls.nix {
                inherit (packageSet.moduleScopes) llvmMingwArm64ec;
              };
            in
            packageSet.moduleScopes.nativeArm64ecWine.overrideAttrs (old: {
              pname = "wine-arm64ec-ista";
              version = wine12Version;
              src = wine12Src;
              patches = [
                ./patches/wine-arm64x-basereloc-fix.patch
                ./patches/wine-arm64ec-worklist-fallback.patch
                ./patches/wine-arm64ec-rpcrt4-delayimport-fix.patch
                ./patches/wine-dotnet-context-callback-fallback.patch
              ];
              env = (old.env or { }) // {
                NIX_CFLAGS_COMPILE = "-O2 -g0";
                CFLAGS = "-O2 -g0";
                CROSSCFLAGS = "-O2 -g0";
                CROSSDEBUG = "none";
              };
              # Keep GNU strip away from ARM64X/CHPE PE DLLs; PE debug info is
              # disabled via CROSSDEBUG=none and Linux ELF binaries/libs are
              # stripped explicitly in postInstall below.
              dontStrip = true;
              postInstall = (old.postInstall or "") + ''
                # Drop static import libraries not needed at runtime.
                rm -f "$out"/lib/wine/*/*.a

                # Strip only native Linux ELF binaries and Unix-side .so modules.
                find "$out/lib/wine/aarch64-unix" "$out/bin" -type f -executable 2>/dev/null | while IFS= read -r f; do
                  if head -c 4 "$f" | grep -q $'\x7fELF'; then
                    strip --strip-unneeded "$f" 2>/dev/null || true
                  fi
                done

                install -Dm644 \
                  ${fexWineDlls}/lib/wine/aarch64-windows/libarm64ecfex.dll \
                  "$out/lib/wine/aarch64-windows/libarm64ecfex.dll"
                install -Dm644 \
                  ${fexWineDlls}/lib/wine/aarch64-windows/libwow64fex.dll \
                  "$out/lib/wine/aarch64-windows/libwow64fex.dll"
                install -Dm755 \
                  ${fexWineDlls}/lib/wine/aarch64-unix/libarm64ecfex.so \
                  "$out/lib/wine/aarch64-unix/libarm64ecfex.so"
                install -Dm755 \
                  ${fexWineDlls}/lib/wine/aarch64-unix/libwow64fex.so \
                  "$out/lib/wine/aarch64-unix/libwow64fex.so"

                cat > user4k-exec.c <<'EOF'
                #define _GNU_SOURCE
                #include <stdio.h>
                #include <sys/auxv.h>
                #include <sys/prctl.h>
                #include <unistd.h>

                #define PR_AURORA_SET_EXEC_PAGE_SIZE 0x41555001UL
                #define PR_AURORA_SET_DEFAULT_PAGE_SIZE 0x41555003UL

                int main(int argc, char **argv) {
                    (void)argc;
                    if (getauxval(AT_PAGESZ) != 4096UL) {
                        (void)prctl(PR_AURORA_SET_DEFAULT_PAGE_SIZE, 4096UL, 0UL, 0UL, 0UL);
                        (void)prctl(PR_AURORA_SET_EXEC_PAGE_SIZE, 4096UL, 0UL, 0UL, 0UL);
                    }
                    execv(TARGET_PATH, argv);
                    perror("execv");
                    return 127;
                }
                EOF

                # Wrap the underlying ELF binaries (`.wine` created by nixpkgs'
                # makeWrapper, falling back to `wine`, plus `wineserver`) rather
                # than the `bin/wine` shell script so symlinks like `wineboot ->
                # wine` preserve `argv[0]` through `--inherit-argv0` and
                # `WINELOADER` child launches also enter 4 KiB mode.
                if [ -x "$out/bin/.wine" ] && [ ! -L "$out/bin/.wine" ]; then
                  mv "$out/bin/.wine" "$out/bin/.wine-real"
                  "$CC" -O2 -s -Wall -Wextra \
                    -DTARGET_PATH="\"$out/bin/.wine-real\"" \
                    user4k-exec.c -o "$out/bin/.wine"
                elif [ -x "$out/bin/wine" ] && [ ! -L "$out/bin/wine" ]; then
                  mv "$out/bin/wine" "$out/bin/.wine-real"
                  "$CC" -O2 -s -Wall -Wextra \
                    -DTARGET_PATH="\"$out/bin/.wine-real\"" \
                    user4k-exec.c -o "$out/bin/wine"
                fi

                if [ -x "$out/bin/wineserver" ] && [ ! -L "$out/bin/wineserver" ]; then
                  mv "$out/bin/wineserver" "$out/bin/.wineserver-real"
                  "$CC" -O2 -s -Wall -Wextra \
                    -DTARGET_PATH="\"$out/bin/.wineserver-real\"" \
                    user4k-exec.c -o "$out/bin/wineserver"
                fi
              '';
              meta = (old.meta or { }) // {
                mainProgram = "wine";
              };
              passthru = (old.passthru or { }) // {
                inherit fexWineDlls;
              };
            });

          runtimeModules =
            if isAarch64 then
              let
                mkRuntime = pkgs.callPackage "${nix-overlayfs}/packages/mk-runtime.nix" { };
                aarch64Runtime =
                  (mkRuntime {
                    windowsArch = "wow64";
                    id = "native-arm64ec-wow64-ista";
                    wine = istaWineAarch64;
                    backend = "wine-arm64ec-fex";
                    preferredInstallerArchitecture = "x64";
                    capabilities = {
                      supportsWin32WoW = true;
                      usesFexWoa = true;
                    };
                    extraPreCommands = ''
                      if [ -f "$WINEPREFIX/system.reg" ] && [ -w "$WINEPREFIX/system.reg" ]; then
                        ${pkgs.gawk}/bin/awk '
                          /^\[/ {
                            in_display_class = ($0 ~ /^\[System\\\\ControlSet001\\\\Control\\\\Class\\\\\{4D36E968-E325-11CE-BFC1-08002BE10318\}\\\\0000\]/)
                            skip_cont = 0
                          }
                          skip_cont {
                            if ($0 !~ /\\$/) skip_cont = 0
                            next
                          }
                          in_display_class && /^#link$/ { next }
                          in_display_class && /^"SymbolicLinkValue"=hex\(6\):/ {
                            if ($0 ~ /\\$/) skip_cont = 1
                            next
                          }
                          /^"SymbolicLinkValue"=hex\(6\):/ && prev != "#link" && (prev ~ /^\[/ || prev ~ /^#time=/) { print "#link" }
                          { print; prev = $0 }
                        ' "$WINEPREFIX/system.reg" > "$WINEPREFIX/system.reg.linkfix" \
                          && mv "$WINEPREFIX/system.reg.linkfix" "$WINEPREFIX/system.reg"
                      fi

                      # Keep Wine's builtin DirectShow quartz.dll from shadowing
                      # ISTA's managed Quartz.NET assembly (Quartz.dll).
                      case ";''${WINEDLLOVERRIDES:-};" in
                        *";quartz="*) ;;
                        *) export WINEDLLOVERRIDES="''${WINEDLLOVERRIDES:+''${WINEDLLOVERRIDES};}quartz=n,b" ;;
                      esac

                      # Wine 12.0 added ARM64 Wine Mono (`MONO_ARCH "arm64"`).
                      # Suppress interactive Mono/Gecko download prompts during
                      # pre-.NET prefix updates (such as the `fonts` layer) when
                      # native .NET Framework (`clr.dll`) is not installed yet.
                      if [ ! -e "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/clr.dll" ]; then
                        case ";''${WINEDLLOVERRIDES:-};" in
                          *";mscoree="*) ;;
                          *) export WINEDLLOVERRIDES="''${WINEDLLOVERRIDES:+''${WINEDLLOVERRIDES};}mscoree,mshtml=" ;;
                        esac
                      fi

                      # Use nixpkgs' ABI-matched Mesa (same glibc as Wine) so host
                      # /run/opengl-driver Mesa built against a newer glibc does not
                      # fail dlopen under Wine, and prefer WineD3D Vulkan so WPF
                      # avoids partial-present artifacts under software GL.
                      export __EGL_VENDOR_LIBRARY_FILENAMES="''${__EGL_VENDOR_LIBRARY_FILENAMES:-${pkgs.mesa}/share/glvnd/egl_vendor.d/50_mesa.json}"
                      export LIBGL_DRIVERS_PATH="''${LIBGL_DRIVERS_PATH:-${pkgs.mesa}/lib/dri}"
                      case ":''${LD_LIBRARY_PATH:-}:" in
                        *":${pkgs.mesa}/lib:"*) ;;
                        *) export LD_LIBRARY_PATH="${pkgs.mesa}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
                      esac
                      export WINE_D3D_CONFIG="''${WINE_D3D_CONFIG:-renderer=vulkan}"
                      if [ -z "''${VK_DRIVER_FILES:-}" ]; then
                        if [ -r /run/opengl-driver/share/vulkan/icd.d/aurora_icd.aarch64.json ]; then
                          export VK_DRIVER_FILES="/run/opengl-driver/share/vulkan/icd.d/aurora_icd.aarch64.json:${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.aarch64.json"
                        else
                          export VK_DRIVER_FILES="${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.aarch64.json"
                        fi
                      fi

                      for dir in system32 syswow64 sysarm32; do
                        mkdir -p "$WINEPREFIX/drive_c/windows/$dir"
                        if [ "$(readlink "$WINEPREFIX/drive_c/windows/$dir/xtajit64.dll" 2>/dev/null || true)" != "${istaWineAarch64}/lib/wine/aarch64-windows/libarm64ecfex.dll" ]; then
                          ln -sfn \
                            ${istaWineAarch64}/lib/wine/aarch64-windows/libarm64ecfex.dll \
                            "$WINEPREFIX/drive_c/windows/$dir/xtajit64.dll"
                        fi
                        if [ "$(readlink "$WINEPREFIX/drive_c/windows/$dir/xtajit.dll" 2>/dev/null || true)" != "${istaWineAarch64}/lib/wine/aarch64-windows/libwow64fex.dll" ]; then
                          ln -sfn \
                            ${istaWineAarch64}/lib/wine/aarch64-windows/libwow64fex.dll \
                            "$WINEPREFIX/drive_c/windows/$dir/xtajit.dll"
                        fi
                      done
                    '';
                    extraPostCommands = "";
                  })
                  // {
                    mkPrefixInitCommands = session: ''
                      ${session.commands.wine} reg add 'HKLM\Software\Microsoft\Wow64' /v amd64 /d libarm64ecfex.dll /f
                      ${session.commands.wine} reg add 'HKLM\Software\Microsoft\Wow64\amd64' /ve /d libarm64ecfex.dll /f
                      ${session.commands.wine} reg add 'HKLM\Software\Microsoft\Wow64' /v x86 /d libwow64fex.dll /f
                      ${session.commands.wine} reg add 'HKLM\Software\Microsoft\Wow64\x86' /ve /d libwow64fex.dll /f
                      ${session.commands.wine} reg add 'HKLM\System\CurrentControlSet\Control\Session Manager\KnownDLLs' /v xtajit /d libwow64fex.dll /f
                      ${session.commands.wine} reg add 'HKLM\System\CurrentControlSet\Control\Session Manager\KnownDLLs' /v xtajit64 /d libarm64ecfex.dll /f
                      ${session.commands.wineserver} --wait
                    '';
                  };
              in
              pkgs.callPackage "${nix-overlayfs}/packages/wine-modules" {
                overlayfsLib = packageSet.lib;
                runtime = aarch64Runtime;
              }
            else
              packageSet.moduleScopes.makeNativeModules {
                wine = istaWineX86_64;
                windowsArch = "wow64";
                id = "native-wow64-ista";
              };

          # On aarch64-linux (Linux 7.4 kernel overlayfs), unlinked/renamed
          # overlayfs workdir entries (./work/work/#NNN) have mode 0000 and
          # cannot be accessed by `chmod --recursive a+rw ./` after unshare
          # exits. Restrict the chmod to ./data for ISTA's large overlay builds
          # while leaving cached dependency derivations untouched.
          aarch64OverlayfsLib = packageSet.lib.overrideScope (
            final: prev: {
              mkWindowsPackage =
                args:
                if
                  builtins.elem (args.pname or "") [
                    "bmw-ista-standalone"
                    "bmw-ista-performance-layer"
                  ]
                then
                  final.callPackage "${nix-overlayfs}/lib/mkWindowsPackage.nix" {
                    mkOverlayfsPackage =
                      overlayArgs:
                      final.mkOverlayfsPackage (
                        overlayArgs
                        // {
                          basePackage = overlayArgs.basePackage.overrideAttrs (old: {
                            buildPhase =
                              builtins.replaceStrings
                                [ "chmod --recursive a+rw ./\n" ]
                                [
                                  ''
                                    find ./data \( -type c -o -type b -o -type p -o -type s \) -delete
                                    rm -rf ./data/drive_c/users/nixbld/AppData/Local/Temp
                                    chmod --recursive a+rw ./data
                                  ''
                                ]
                                old.buildPhase;
                          });
                        }
                      );
                  } args
                else
                  prev.mkWindowsPackage args;
            }
          );

          # On x86_64-linux, instantiate every derivation in the
          # installed-prefix pipeline with the frozen package set so updating
          # runtime wrappers cannot perturb the 182 GiB installation derivation.
          # On aarch64-linux, build and run with the ARM64EC + FEX modules.
          ista = buildPkgs.callPackage ./package.nix {
            inherit (pkgs)
              dwarfs
              ffmpeg-headless
              libpng
              mozjpeg
              ;
            overlayfsLib = if isAarch64 then aarch64OverlayfsLib else packageSet.lib;
            modules = runtimeModules;
            buildOverlayfsLib = if isAarch64 then aarch64OverlayfsLib else buildPackageSet.lib;
            buildModules = if isAarch64 then runtimeModules else buildPackageSet.moduleScopes.nativeModules;
          };
          standardTools = pkgs.callPackage ./standard-tools.nix { };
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
          packages = {
            default = ista;
            bmw-ista = ista;
            bmw-ista-torrent = ista.torrentBundle;
            bmw-ista-sources = ista.installerBundle;
            bmw-ista-dotnet48-runtime = ista.dotnet48Runtime;
            bmw-ista-extracted = ista.extracted;
            bmw-ista-installed = ista.rawInstalledPrefix;
            bmw-ista-appdata-dwarfs = ista.appdataDwarfs;
            bmw-ista-sqlitedbs-raw = ista.sqlitedbsRaw;
            bmw-ista-streamdb-transcoded = ista.streamdbTranscoded;
            bmw-ista-sqlitedbs-dwarfs = ista.sqlitedbsDwarfs;
            bmw-ista-wine-patches = ista.winePatches;
            bmw-ista-performance-layer = ista.performanceLayer;
            bmw-ista-direct-enet = ista.directEnetPackage;
            bmw-ista-direct-enet-unoptimized = ista.unoptimizedDirectEnetPackage;
            bmw-standard-tools-torrent = standardTools.torrentBundle;
            bmw-standard-tools-msi = standardTools.msiFile;
            bmw-standard-tools-extracted = standardTools.extracted;
            bmw-standard-tools-ncsexper = standardTools.ncsexper;
            ista-wine = if isAarch64 then istaWineAarch64 else istaWineX86_64;
            enet-vcan-client = enetVcanClient;
            enet-vcan-simulator = enetVcanSimulator;
            test-ista-core-diagnostics = coreDiagnosticsTest;
            benchmark-ista-performance = performanceBenchmark;
          }
          // pkgs.lib.optionalAttrs isAarch64 {
            ista-base-env = runtimeModules.base-env;
            ista-vcrun2013 = ista.vcrun2013;
            ista-vcrun2022 = runtimeModules.vcrun2022;
            ista-webview2 = runtimeModules.webview2;
            ista-win10 = runtimeModules.win10;
            ista-fonts = runtimeModules.fonts;
          };

          apps = {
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

          checks = {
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
                  # Do not follow the flake input symlink into the Nix store.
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
