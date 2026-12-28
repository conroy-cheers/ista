{
  lib,
  linkFarm,
  runCommand,
  fetchtorrent,
  callPackage,
  dwarfs,
  ffmpeg-headless,
  libpng,
  mozjpeg,
  x264,
  fuse-overlayfs,
  fuse3,
  util-linux,
  overlayfsLib,
  modules,
}:
let
  version = "4.59.40";
  sourceFiles = [
    {
      name = "BMW_ISTA+4.59.40_Standalone.exe";
      hash = "sha256-6eoNQgYbEFnp4G43m+3OhlfrFgObyWmpLF+RbVbYhOU=";
    }
    {
      name = "BMW_Group_ISTA.7z";
      hash = "sha256-BFyLqzKtw345gNnt0ygsSzsj4hto/p6vEaT28F99uho=";
    }
    {
      name = "BMW_Group_ISTA-FILES.7z";
      hash = "sha256-tx8Vq+6Tee6XRvYPkOcd4ewzd/HZYVcpXZGAtUq8W1E=";
    }
  ];

  # The large data is the same on every architecture, so pin it by content:
  # x86_64 and aarch64 then share one store path, and a copy built on either
  # serves both. Nix would keep using an old output after its recipe changed,
  # so the name carries a hash of the recipe files: any edit to them requires
  # a rebuild and a fresh outputHash.
  pinOutput =
    { hash, recipe }:
    drv:
    drv.overrideAttrs (old: {
      name = "${old.pname}-${version}-${
        lib.substring 0 8 (
          builtins.hashString "sha256" (
            lib.concatMapStrings (source: source.hash) sourceFiles
            + lib.concatMapStrings builtins.readFile recipe
          )
        )
      }";
      outputHash = hash;
      outputHashMode = "recursive";
    });

  torrentBundle =
    (fetchtorrent {
      name = "bmw-ista-${version}-torrent";
      url = "magnet:?xt=urn:btih:CECCA551E52C2A00CE3BAE7BDEE0DDD2271B0216&tr=http%3A%2F%2Fbt.t-ru.org%2Fann%3Fmagnet&dn=BMW%20ISTA%2B%204.59.40%20Standalone%20%5B03.2026%5D";
      hash = "sha256-zvGO7UN3Ptj4r5qMp1jYgWotM9qBc6ELFQ99YVlezLI=";
      backend = "transmission";
      flatten = true;
      postFetch = ''
        required_names=(
          ${lib.concatMapStringsSep "\n" (source: lib.escapeShellArg source.name) sourceFiles}
        )
        validation_failed=0

        for name in "''${required_names[@]}"; do
          if [ ! -f "$out/$name" ]; then
            echo "error: torrent did not contain required source: $name" >&2
            validation_failed=1
          fi
        done

          shopt -s dotglob nullglob
          for path in "$out"/*; do
            keep=0
            for name in "''${required_names[@]}"; do
              if [ "$path" = "$out/$name" ]; then
                keep=1
                break
              fi
            done
            if [ "$keep" -eq 0 ]; then
            rm -rf -- "$path"
          fi
        done

        if [ "$(find "$out" -mindepth 1 -maxdepth 1 | wc -l)" -ne "''${#required_names[@]}" ]; then
          echo "error: torrent pruning did not produce the expected source set" >&2
          validation_failed=1
        fi
        if [ "$validation_failed" -ne 0 ]; then
          touch "$out/.source-validation-failed"
        fi
      '';
      meta = {
        description = "Pruned private source bundle for BMW ISTA+ ${version}";
        license = lib.licenses.unfree;
        hydraPlatforms = [ ];
      };
    }).overrideAttrs
      (_: {
        pname = "bmw-ista-torrent";
        inherit version;
        allowSubstitutes = false;
        preferLocalBuild = true;
      });

  # Re-materializing each member as its original flat fixed-output path keeps
  # the source link farm and extraction derivation inputs stable.
  mkTorrentFile =
    source:
    runCommand source.name
      {
        outputHash = source.hash;
        outputHashAlgo = null;
        outputHashMode = "flat";
        allowSubstitutes = false;
        preferLocalBuild = true;
      }
      ''
        cp -- ${lib.escapeShellArg "${torrentBundle}/${source.name}"} "$out"
      '';

  sourceOutputs = builtins.map mkTorrentFile sourceFiles;
  installerBundle = linkFarm "bmw-ista-${version}-installer" (
    lib.zipListsWith (source: path: {
      inherit (source) name;
      inherit path;
    }) sourceFiles sourceOutputs
  );

  vcrun2013 = callPackage ../runtime/vcrun2013.nix {
    inherit overlayfsLib;
    runtime = modules.runtime;
  };

  dotnet48Runtime = callPackage ../runtime/dotnet48-runtime.nix {
    inherit overlayfsLib;
    runtime = modules.runtime;
  };

  extracted = callPackage ./extract.nix {
    inherit installerBundle version;
  };

  appSlim =
    pinOutput
      {
        hash = "sha256-k/9cC9Zt1TPTq9kQswnFc0ItNep1BF1AojKnAe8O/mw=";
        recipe = [
          ./extract.nix
          ./app-slim.nix
        ];
      }
      (
        callPackage ./app-slim.nix {
          inherit version;
          extractedApp = extracted;
        }
      );

  appdataDwarfs =
    pinOutput
      {
        hash = "sha256-B/PF77FFoN9wSLFORFcImr/uJdyioxpuIAM1ypd8Qt8=";
        recipe = [
          ./extract.nix
          ./appdata-dwarfs.nix
        ];
      }
      (
        callPackage ./appdata-dwarfs.nix {
          inherit dwarfs version;
          extractedApp = extracted;
        }
      );

  streamdbTranscoded = callPackage ./streamdb-transcoded.nix {
    inherit
      ffmpeg-headless
      libpng
      mozjpeg
      version
      x264
      ;
    sqlitedbsRaw = extracted.sqlitedbs;
  };

  lookupdbsPlain = callPackage ./lookupdbs-plain.nix {
    inherit appSlim version;
    sqlitedbsRaw = extracted.sqlitedbs;
  };

  sqlitedbsDwarfs =
    pinOutput
      {
        hash = "sha256-48JgUPsW4IicWBoNRsLWjzKAOGdGABtENmvGmY5xN4g=";
        recipe = [
          ./extract.nix
          ./streamdb-transcoded.nix
          ../../tools/png2mozjpeg.c
          ./lookupdbs-plain.nix
          ../../tools/decrypt-sds-rc4.py
          ../../tools/diagdoc-indexes.sql
          ./sqlitedbs-dwarfs.nix
        ];
      }
      (
        callPackage ./sqlitedbs-dwarfs.nix {
          inherit dwarfs version;
          sqlitedbsRaw = extracted.sqlitedbs;
          overrides = [
            streamdbTranscoded
            lookupdbsPlain
          ];
        }
      );

  rawPackage =
    runCommand "bmw-ista-standalone-${version}"
      {
        passthru = {
          basePackage = appSlim;
          overlayDependencies = [ ];
          runtimeEnvVars = { };
        };
      }
      ''
        mkdir -p "$out"
        ln -s ${appSlim} "$out/basePackage"
      '';

  winePatches = callPackage ./wine-patches.nix {
    inherit version;
    installedPrefix = rawPackage.basePackage;
  };

  performanceLayer = callPackage ./performance-layer.nix {
    inherit version;
    # The final, lightweight post-install layer uses the local composer so the
    # base environment's Wine control files survive dependency composition.
    # The enormous raw ISTA install remains pinned to the clean build input.
    inherit overlayfsLib;
    runtime = modules.runtime;
    dependencies = [
      modules.win10
      dotnet48Runtime
      vcrun2013
      modules.vcrun2022
      modules.webview2
      modules.fonts
      rawPackage
      winePatches
    ];
  };

  mkFinalPackage =
    {
      baseLayer,
      executableName,
      overlayDependencies ? [ ],
      runtimeEnvVars ? { },
    }:
    overlayfsLib.composeWindowsLayers {
      runtime = modules.runtime;
      packageName = "BMW/ISTA";
      inherit
        baseLayer
        executableName
        overlayDependencies
        runtimeEnvVars
        ;
      executablePath = "${modules.runtime.programFilesPath}/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/ISTAGUI.exe";
      workingDirectory = "drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release";
      namespaceMode = "auto";
      stateMode = "persistent";
      extraPreLaunchCommands = ''
        # Chromium's native occlusion heuristics do not understand Wine's
        # embedded child/top-level relationship and can stop presenting ISTA's
        # WebView2 document surface after focus changes.
        # Use ANGLE's direct Vulkan backend rather than D3D11-over-WineD3D:
        # Wine's d3d11 CheckFormatSupport requires both 4x and 8x MSAA before
        # exposing MULTISAMPLE_RENDERTARGET, which fails on GPUs capped at 4x
        # MSAA (e.g. Apple Silicon) and makes ANGLE report GL_MAX_SAMPLES=0,
        # crashing Skia (skia_output_surface_impl.cc). Direct ANGLE Vulkan
        # bypasses WineD3D D3D11 entirely and gives hardware ES 3.2 rendering.
        ista_webview2_args="--use-gl=angle --use-angle=vulkan --disable-direct-composition --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion,UseEcoQoSForBackgroundProcess"
        if [ -n "''${WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:-}" ]; then
          export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="$ista_webview2_args $WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"
        else
          export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="$ista_webview2_args"
        fi

        # Ensure existing persistent user.reg prefixes also get WPF software
        # rendering so upgrading does not require wiping ~/.local/share/BMW/ISTA.
        if [ -f "$tempdir/overlay/user.reg" ] \
          && ! grep -q '^"DisableHWAcceleration"=dword:00000001' "$tempdir/overlay/user.reg"; then
          printf '\n[Software\\\\Microsoft\\\\Avalon.Graphics]\n"DisableHWAcceleration"=dword:00000001\n' \
            >> "$tempdir/overlay/user.reg"
        fi

        # Mount read-only diagnostic trees (Ecu, Testmodule, IDESModule) from
        # DwarFS outside the Wine prefix layer.
        ista_root="$tempdir/overlay/drive_c/Program Files/BMW/ISPI/TRIC/ISTA"
        ista_appdata_mnt="$tempdir/appdata"
        mkdir -p "$ista_appdata_mnt"
        ${dwarfs}/bin/dwarfs \
          "${appdataDwarfs}/appdata.dwarfs" \
          "$ista_appdata_mnt" \
          -o readonly \
          -o cachesize=128M \
          -o workers=2 \
          -o cache_files \
          -o cache_sparse \
          -o tidy_strategy=time \
          -o tidy_interval=5m \
          -o tidy_max_age=10m

        for ista_sub in Ecu Testmodule IDESModule; do
          mkdir -p "$ista_root/$ista_sub"
          if [ "''${NIX_OVERLAYFS_DIRECT_MODE:-0}" = 1 ]; then
            ista_sub_upper="$appdir/.nix-overlayfs/appdata-$ista_sub-upper"
            ista_sub_work="$appdir/.nix-overlayfs/appdata-$ista_sub-work"
            mkdir -p "$ista_sub_upper"
            rm -rf "$ista_sub_work"
            mkdir -p "$ista_sub_work"
            ${fuse-overlayfs}/bin/fuse-overlayfs \
              -o "lowerdir=$ista_appdata_mnt/$ista_sub,upperdir=$ista_sub_upper,workdir=$ista_sub_work" \
              "$ista_root/$ista_sub"
          else
            ${util-linux}/bin/mount --bind "$ista_appdata_mnt/$ista_sub" "$ista_root/$ista_sub"
          fi
        done

        # Mount the SQLite databases outside the Wine prefix layer so DB
        # storage and compression can iterate independently of the Wine prefix.
        ista_sqlitedbs_target="$ista_root/SQLiteDBs"
        mkdir -p "$ista_sqlitedbs_target"
        ${dwarfs}/bin/dwarfs \
          "${sqlitedbsDwarfs}/sqlitedbs.dwarfs" \
          "$ista_sqlitedbs_target" \
          -o readonly \
          -o cachesize=512M \
          -o workers=4 \
          -o cache_files \
          -o cache_sparse \
          -o tidy_strategy=time \
          -o tidy_interval=5m \
          -o tidy_max_age=10m

        # ISTA creates a UUID-named log tree for each operation. These paths are
        # deeper than nix-overlayfs's generic writable-directory skeleton, so
        # materialize their parents explicitly in the persistent upper layer.
        mkdir -p \
          "$appdir/drive_c/ProgramData/BMW/ISPI/logs/TRIC/ISTA" \
          "$appdir/drive_c/ProgramData/BMW/ISPI/data/TRIC/ISTA/Transactions"
        chmod u+rwx \
          "$appdir/drive_c/ProgramData/BMW/ISPI/logs/TRIC/ISTA" \
          "$appdir/drive_c/ProgramData/BMW/ISPI/data/TRIC/ISTA/Transactions"
      '';
      extraPostLaunchCommands = ''
        ista_root="$tempdir/overlay/drive_c/Program Files/BMW/ISPI/TRIC/ISTA"
        for ista_mnt in \
          "$ista_root/SQLiteDBs" \
          "$ista_root/Ecu" \
          "$ista_root/Testmodule" \
          "$ista_root/IDESModule" \
          "$tempdir/appdata"
        do
          if [ -d "$ista_mnt" ]; then
            ${fuse3}/bin/fusermount3 -u "$ista_mnt" 2>/dev/null \
              || ${fuse3}/bin/fusermount3 -uz "$ista_mnt" 2>/dev/null \
              || ${util-linux}/bin/umount -l "$ista_mnt" 2>/dev/null \
              || true
          fi
        done
      '';
    };

  compatibilityLayer = {
    basePackage = winePatches.basePackage;
    overlayDependencies = [ rawPackage ];
    runtimeEnvVars = { };
  };
  compatibilityDependencies = [
    modules.win10
    dotnet48Runtime
    vcrun2013
    modules.vcrun2022
    modules.webview2
    modules.fonts
  ];

  finalPackage = mkFinalPackage {
    baseLayer = performanceLayer;
    executableName = "bmw-ista";
  };
  directEnetPackage = mkFinalPackage {
    baseLayer = performanceLayer;
    executableName = "bmw-ista-direct-enet";
    runtimeEnvVars.ISTA_DIRECT_ENET_PERFORMANCE_PROFILE = "1";
  };
  unoptimizedDirectEnetPackage = mkFinalPackage {
    baseLayer = compatibilityLayer;
    overlayDependencies = compatibilityDependencies;
    executableName = "bmw-ista-direct-enet-unoptimized";
    runtimeEnvVars.ISTA_DIRECT_ENET_PERFORMANCE_PROFILE = "1";
  };
in
finalPackage.overrideAttrs (old: {
  pname = "bmw-ista-standalone-overlay";
  inherit version;
  meta = (old.meta or { }) // {
    description = "BMW ISTA+ standalone diagnostic utility packaged for Wine";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    mainProgram = "bmw-ista";
  };
  passthru = (old.passthru or { }) // {
    inherit
      appSlim
      extracted
      installerBundle
      sourceOutputs
      torrentBundle
      vcrun2013
      dotnet48Runtime
      performanceLayer
      directEnetPackage
      unoptimizedDirectEnetPackage
      ;
    sqlitedbsRaw = extracted.sqlitedbs;
    inherit streamdbTranscoded lookupdbsPlain sqlitedbsDwarfs;
    inherit appdataDwarfs;
    sqlitedbs = sqlitedbsDwarfs;
    inherit winePatches;
    sourceFiles = builtins.map (source: source.name) sourceFiles;
  };
})
