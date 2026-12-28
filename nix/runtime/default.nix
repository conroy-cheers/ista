{
  pkgs,
  nix-overlayfs,
  packageSet,
  wine,
  isAarch64,
}:
let
  mkRuntime = pkgs.callPackage "${nix-overlayfs}/packages/mk-runtime.nix" { };

  # nix-overlayfs composes registries as JSON, which drops Wine's `#link`
  # markers. Without them CurrentControlSet is an ordinary, nearly empty key:
  # Wine finds no services, mountmgr never starts, and installers fail because
  # the prefix has no drives. Restore the markers before each Wine session.
  restoreRegistryLinks = ''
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
  '';

  aarch64Runtime =
    (mkRuntime {
      windowsArch = "wow64";
      id = "native-arm64ec-wow64-ista";
      inherit wine;
      backend = "wine-arm64ec-fex";
      preferredInstallerArchitecture = "x64";
      capabilities = {
        supportsWin32WoW = true;
        usesFexWoa = true;
      };
      extraPreCommands = ''
        ${restoreRegistryLinks}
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
          if [ "$(readlink "$WINEPREFIX/drive_c/windows/$dir/xtajit64.dll" 2>/dev/null || true)" != "${wine}/lib/wine/aarch64-windows/libarm64ecfex.dll" ]; then
            ln -sfn \
              ${wine}/lib/wine/aarch64-windows/libarm64ecfex.dll \
              "$WINEPREFIX/drive_c/windows/$dir/xtajit64.dll"
          fi
          if [ "$(readlink "$WINEPREFIX/drive_c/windows/$dir/xtajit.dll" 2>/dev/null || true)" != "${wine}/lib/wine/aarch64-windows/libwow64fex.dll" ]; then
            ln -sfn \
              ${wine}/lib/wine/aarch64-windows/libwow64fex.dll \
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

  # Overlay builds leave character-device whiteouts for Wine's deleted
  # dllXXXX.tmp files, which the Nix store cannot hold. On aarch64-linux (Linux
  # 7.4 kernel overlayfs), unlinked/renamed overlayfs workdir entries
  # (./work/work/#NNN) also have mode 0000 and cannot be accessed by
  # `chmod --recursive a+rw ./` after unshare exits. Drop the special files and
  # restrict the chmod to ./data for ISTA's own overlay build while leaving
  # cached dependency derivations untouched.
  istaOverlayfsLib = packageSet.lib.overrideScope (
    final: prev: {
      mkWindowsPackage =
        args:
        if (args.pname or "") == "bmw-ista-performance-layer" then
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

  modules =
    if isAarch64 then
      pkgs.callPackage "${nix-overlayfs}/packages/wine-modules" {
        overlayfsLib = packageSet.lib;
        runtime = aarch64Runtime;
      }
    else
      packageSet.moduleScopes.makeNativeModules {
        inherit wine;
        windowsArch = "wow64";
        id = "native-wow64-ista";
        extraPreCommands = restoreRegistryLinks;
      };
in
{
  inherit wine modules;
  overlayfsLib = istaOverlayfsLib;
}
