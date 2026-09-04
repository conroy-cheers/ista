{
  lib,
  linkFarm,
  runCommand,
  fetchtorrent,
  callPackage,
  overlayfsLib,
  modules,
  buildOverlayfsLib ? overlayfsLib,
  buildModules ? modules,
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
        license = lib.licenses.unfreeRedistributable;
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
  # the installer farm, and therefore the 182 GiB installed prefix, identical
  # to the previously validated package input.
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

  vcrun2013 = callPackage ./vcrun2013.nix {
    overlayfsLib = buildOverlayfsLib;
    runtime = buildModules.runtime;
  };

  dotnet48Runtime = callPackage ./dotnet48-runtime.nix {
    overlayfsLib = buildOverlayfsLib;
    runtime = buildModules.runtime;
  };

  rawPackage = buildOverlayfsLib.mkWindowsPackage {
    inherit (buildModules) runtime;
    pname = "bmw-ista-standalone";
    inherit version;
    src = installerBundle;
    packageName = "BMW/ISTA";

    executableName = "bmw-ista";
    executablePath = "${modules.runtime.programFilesPath}/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/ISTAGUI.exe";
    workingDirectory = "drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release";

    overlayDependencies = [
      buildModules.win10
      buildModules.dotnet-framework-4-8
      vcrun2013
      buildModules.vcrun2022
      buildModules.webview2
    ];

    buildNamespaceMode = "auto";
    namespaceMode = "auto";
    stateMode = "persistent";
    wineserverWaitTimeout = 300;

    unshareInstall =
      { session, ... }:
      ''
        installer=${lib.escapeShellArg "${installerBundle}/BMW_ISTA+4.59.40_Standalone.exe"}
        status=0

        "${session.commands.wine}" "$installer" \
          /aespassword netmanbmw \
          /exenoui /qn /norestart || status=$?

        # Windows ERROR_SUCCESS_REBOOT_REQUIRED is reported as 194 by Unix shells.
        if [ "$status" -ne 0 ] && [ "$status" -ne 194 ]; then
          exit "$status"
        fi

        # The bundled Edge updater intentionally remains resident after setup.
        ${session.commands.wineserver} -k || true
        ${session.commands.wineserver} --wait || true

        test -f "$WINEPREFIX/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/ISTAGUI.exe"
      '';
  };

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
      buildModules.win10
      dotnet48Runtime
      vcrun2013
      buildModules.vcrun2022
      buildModules.webview2
      buildModules.fonts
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
        ista_webview2_args="--disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion,UseEcoQoSForBackgroundProcess"
        if [ -n "''${WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:-}" ]; then
          export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="$ista_webview2_args $WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"
        else
          export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="$ista_webview2_args"
        fi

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
    };

  compatibilityLayer = {
    basePackage = winePatches.basePackage;
    overlayDependencies = [ rawPackage ];
    runtimeEnvVars = { };
  };
  compatibilityDependencies = [
    buildModules.win10
    dotnet48Runtime
    vcrun2013
    buildModules.vcrun2022
    buildModules.webview2
    buildModules.fonts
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
    license = lib.licenses.unfreeRedistributable;
    platforms = [ "x86_64-linux" ];
    mainProgram = "bmw-ista";
  };
  passthru = (old.passthru or { }) // {
    inherit
      installerBundle
      sourceOutputs
      torrentBundle
      vcrun2013
      dotnet48Runtime
      performanceLayer
      directEnetPackage
      unoptimizedDirectEnetPackage
      ;
    rawInstalledPrefix = rawPackage.basePackage;
    inherit winePatches;
    sourceFiles = builtins.map (source: source.name) sourceFiles;
  };
})
