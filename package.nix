{
  lib,
  linkFarm,
  requireFile,
  callPackage,
  overlayfsLib,
  modules,
  buildOverlayfsLib ? overlayfsLib,
  buildModules ? modules,
}:
let
  version = "4.59.40";

  setup = requireFile {
    name = "BMW_ISTA+4.59.40_Standalone.exe";
    hash = "sha256-6eoNQgYbEFnp4G43m+3OhlfrFgObyWmpLF+RbVbYhOU=";
    message = ''
      Import BMW_ISTA+4.59.40_Standalone.exe from the private distribution with:
        nix-store --add-fixed sha256 BMW_ISTA+4.59.40_Standalone.exe
    '';
  };

  msiArchive = requireFile {
    name = "BMW_Group_ISTA.7z";
    hash = "sha256-BFyLqzKtw345gNnt0ygsSzsj4hto/p6vEaT28F99uho=";
    message = ''
      Import BMW_Group_ISTA.7z from the private distribution with:
        nix-store --add-fixed sha256 BMW_Group_ISTA.7z
    '';
  };

  payloadArchive = requireFile {
    name = "BMW_Group_ISTA-FILES.7z";
    hash = "sha256-tx8Vq+6Tee6XRvYPkOcd4ewzd/HZYVcpXZGAtUq8W1E=";
    message = ''
      Import BMW_Group_ISTA-FILES.7z from the private distribution with:
        nix-store --add-fixed sha256 BMW_Group_ISTA-FILES.7z
    '';
  };

  installerBundle = linkFarm "bmw-ista-${version}-installer" [
    {
      name = "BMW_ISTA+4.59.40_Standalone.exe";
      path = setup;
    }
    {
      name = "BMW_Group_ISTA.7z";
      path = msiArchive;
    }
    {
      name = "BMW_Group_ISTA-FILES.7z";
      path = payloadArchive;
    }
  ];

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
      vcrun2013
      dotnet48Runtime
      performanceLayer
      directEnetPackage
      unoptimizedDirectEnetPackage
      ;
    rawInstalledPrefix = rawPackage.basePackage;
    inherit winePatches;
    sourceFiles = [
      "BMW_ISTA+4.59.40_Standalone.exe"
      "BMW_Group_ISTA.7z"
      "BMW_Group_ISTA-FILES.7z"
    ];
  };
})
