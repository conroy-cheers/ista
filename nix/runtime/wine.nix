{
  pkgs,
  packageSet,
  isAarch64,
}:
let
  # Use Wine 12.0-rc3 on both architectures with debug info disabled
  # (-g0 / CROSSDEBUG=none) and our minimal ISTA/ARM64EC patchset.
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
    patches = [ ../../patches/wine-dotnet-context-callback-fallback.patch ];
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
        ../../patches/wine-arm64x-basereloc-fix.patch
        ../../patches/wine-arm64ec-worklist-fallback.patch
        ../../patches/wine-arm64ec-rpcrt4-delayimport-fix.patch
        ../../patches/wine-dotnet-context-callback-fallback.patch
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
in
if isAarch64 then istaWineAarch64 else istaWineX86_64
