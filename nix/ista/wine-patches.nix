{
  corefonts,
  fetchurl,
  mono,
  p7zip,
  runCommand,
  installedPrefix,
  version,
}:
let
  dotnet40 = fetchurl {
    url = "https://download.microsoft.com/download/9/5/A/95A9616B-7A37-4AF6-BC36-D6EA96C8DAAE/dotNetFx40_Full_x86_x64.exe";
    hash = "sha256-ZeBkJY8uQYgWswT2Rv+eh68QHkyVUqsGS7dNKBw4ZZ8=";
  };

  patchPrefix =
    runCommand "bmw-ista-wine-patch-prefix-${version}"
      {
        pname = "bmw-ista-wine-patch-prefix";
        inherit version;
      }
      ''
        ista_bin="${installedPrefix}/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release"
        ista_gui="$ista_bin/ISTAGUI.exe"
        test -f "$ista_gui"

        mkdir -p extract/core
        ${p7zip}/bin/7z x -y -oextract ${dotnet40} netfx_Core.mzz >/dev/null
        ${p7zip}/bin/7z x -y -oextract/core extract/netfx_Core.mzz \
          _003_mscoree_dll_amd64 _003_mscoree_dll_x86 >/dev/null

        install -Dm444 extract/core/_003_mscoree_dll_amd64 \
          "$out/drive_c/windows/system32/mscoree.dll"
        install -Dm444 extract/core/_003_mscoree_dll_x86 \
          "$out/drive_c/windows/syswow64/mscoree.dll"
        install -Dm444 ${../../patches/overlay-manifest.json} \
          "$out/overlay-manifest.json"

        # Native WPF asks DirectWrite for the actual Arial family while laying
        # out ISTA's main window. Fontconfig aliases such as Liberation Sans do
        # not satisfy that lookup, so retain the redistributable core fonts in
        # the sparse compatibility prefix.
        mkdir -p "$out/drive_c/windows/Fonts"
        find ${corefonts}/share/fonts/truetype -maxdepth 1 -type f -iname '*.ttf' \
          -exec install -m444 {} "$out/drive_c/windows/Fonts/" \;

        cat > "$out/system.reg" <<'EOF'
        WINE REGISTRY Version 2
        ;; All keys relative to REGISTRY\Machine

        #arch=win64

        [Software\\Microsoft\\Windows\\CurrentVersion\\Fonts]
        "Arial (TrueType)"="Arial.ttf"
        "Arial Bold (TrueType)"="Arial_Bold.ttf"
        "Arial Bold Italic (TrueType)"="Arial_Bold_Italic.ttf"
        "Arial Italic (TrueType)"="Arial_Italic.ttf"
        "Arial Black (TrueType)"="Arial_Black.ttf"

        [Software\\Microsoft\\Windows NT\\CurrentVersion\\Fonts]
        "Arial (TrueType)"="Arial.ttf"
        "Arial Bold (TrueType)"="Arial_Bold.ttf"
        "Arial Bold Italic (TrueType)"="Arial_Bold_Italic.ttf"
        "Arial Italic (TrueType)"="Arial_Italic.ttf"
        "Arial Black (TrueType)"="Arial_Black.ttf"

        [Software\\Microsoft\\.NETFramework]
        "NGenUseService"=dword:00000000

        # dotnet48's installer leaves a large, incomplete background NGen
        # queue.  Do not let every application launch retry that queue; the
        # dedicated performance layer handles the small set we actually use.
        [Software\\Microsoft\\.NETFramework\\v2.0.50727\\NGenService\\Roots]
        "WorkPending"=dword:00000000

        [Software\\Wow6432Node\\Microsoft\\.NETFramework\\v2.0.50727\\NGenService\\Roots]
        "WorkPending"=dword:00000000

        [System\\CurrentControlSet\\Services\\clr_optimization_v4.0.30319_32]
        "Start"=dword:00000003

        [System\\CurrentControlSet\\Services\\clr_optimization_v4.0.30319_64]
        "Start"=dword:00000003

        # The WebView2 runtime is immutable inside the package. Its delayed
        # updater service cannot update the read-only lower layer and holds up
        # Wine service startup while it retries.
        [System\\CurrentControlSet\\Services\\edgeupdate]
        "Start"=dword:00000004

        [System\\CurrentControlSet\\Services\\edgeupdatem]
        "Start"=dword:00000004

        [Software\\BMWGroup\\ISPI\\Rheingold]
        "BMW.Rheingold.CoreFramework.Start.EarlyZgwRepair"="False"
        "BMW.Rheingold.DatabaseProvider.SQLiteConnector.IsConWoyDatabaseEncrypted"="False"
        "BMW.Rheingold.DatabaseProvider.SQLiteConnector.IsDatabaseEncrypted"="False"
        "BMW.Rheingold.Diagnostics.VehicleIdent.VehicleVINValidation.Enabled"="False"
        "BMW.Rheingold.OnlineMode"="False"
        "BMW.Rheingold.Programming.PsdzService.EarlyStart"="False"
        EOF

        # WebView2 139 selects an unimplemented DirectComposition path when it
        # inherits ISTA's Windows 10 profile under Wine. Keep only the browser
        # subprocess on the older application profile; ISTA itself remains on
        # the normal package profile.
        # Also disable WPF D3D9 hardware acceleration so WPF partial-present
        # dirty rects do not black out the chrome surrounding embedded WebView2
        # child windows on Vulkan/XWayland compositors.
        cat > "$out/user.reg" <<'EOF'
        WINE REGISTRY Version 2
        ;; All keys relative to REGISTRY\User\S-1-5-21-0-0-0-1000

        #arch=win64

        [Software\\Microsoft\\Avalon.Graphics]
        "DisableHWAcceleration"=dword:00000001

        [Software\\Wine\\AppDefaults\\msedgewebview2.exe]
        "Version"="win8"
        EOF

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-named-pipe-security.exe \
          ${../../tools/patch-named-pipe-security.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-offline-vin-validation.exe \
          ${../../tools/patch-offline-vin-validation.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-diagnostic-only-defaults.exe \
          ${../../tools/patch-diagnostic-only-defaults.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-offline-state-machine.exe \
          ${../../tools/patch-offline-state-machine.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-direct-enet-performance.exe \
          ${../../tools/patch-direct-enet-performance.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-hsfz-protocol.exe \
          ${../../tools/patch-hsfz-protocol.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-vin-range-query.exe \
          ${../../tools/patch-vin-range-query.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-interaction-titles.exe \
          ${../../tools/patch-interaction-titles.cs}

        ${mono}/bin/mcs \
          -r:${mono}/lib/mono/gac/Mono.Cecil/0.11.1.0__0738eb9f132ed756/Mono.Cecil.dll \
          -out:patch-resizable-window.exe \
          ${../../tools/patch-resizable-window.cs}

        for assembly in \
          IstaOperation.exe \
          IstaOperationController.dll \
          IstaServicesClient.dll \
          IstaServicesController.dll \
          IstaServicesHost.exe \
          RheingoldIDES.dll \
          RheingoldIDESService.exe
        do
          destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/$assembly"
          mkdir -p "$(dirname "$destination")"
          ${mono}/bin/mono patch-named-pipe-security.exe \
            "$ista_bin/$assembly" "$destination"
          chmod 0444 "$destination"
        done

        diagnostics_destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/RheingoldDiagnostics.dll"
        mkdir -p "$(dirname "$diagnostics_destination")"
        ${mono}/bin/mono patch-offline-vin-validation.exe \
          "$ista_bin/RheingoldDiagnostics.dll" "$diagnostics_destination"
        chmod 0444 "$diagnostics_destination"

        session_controller_destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/RheingoldSessionController.dll"
        mkdir -p "$(dirname "$session_controller_destination")"
        ${mono}/bin/mono patch-diagnostic-only-defaults.exe \
          "$ista_bin/RheingoldSessionController.dll" "$session_controller_destination"
        chmod 0444 "$session_controller_destination"

        state_machine_destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/BMW.ISPI.TRIC.ISTA.DiagnoseStateMachine.dll"
        mkdir -p "$(dirname "$state_machine_destination")"
        ${mono}/bin/mono patch-offline-state-machine.exe \
          "$ista_bin/BMW.ISPI.TRIC.ISTA.DiagnoseStateMachine.dll" "$state_machine_destination"
        chmod 0444 "$state_machine_destination"

        for assembly in RheingoldVehicleCommunication.dll RheingoldxVM.dll; do
          destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/$assembly"
          mkdir -p "$(dirname "$destination")"
          ${mono}/bin/mono patch-direct-enet-performance.exe \
            "$ista_bin/$assembly" "$destination"
          chmod 0444 "$destination"
        done

        # Cecil resolves references next to its input, so stage this second
        # patch beside the original assemblies.
        vehicle_communication="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/RheingoldVehicleCommunication.dll"
        mkdir hsfz-patch
        ln -s "$ista_bin"/*.dll hsfz-patch/
        mv -f "$vehicle_communication" hsfz-patch/RheingoldVehicleCommunication.dll
        ${mono}/bin/mono patch-hsfz-protocol.exe \
          hsfz-patch/RheingoldVehicleCommunication.dll "$vehicle_communication"
        chmod 0444 "$vehicle_communication"

        data_connector_destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/RheingoldConWoyDataConnector.dll"
        ${mono}/bin/mono patch-vin-range-query.exe \
          "$ista_bin/RheingoldConWoyDataConnector.dll" "$data_connector_destination"
        chmod 0444 "$data_connector_destination"

        core_framework_destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/RheingoldCoreFramework.dll"
        mkdir -p "$(dirname "$core_framework_destination")"
        ${mono}/bin/mono patch-interaction-titles.exe \
          "$ista_bin/RheingoldCoreFramework.dll" "$core_framework_destination"
        chmod 0444 "$core_framework_destination"

        istagui_destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/ISTAGUI.exe"
        mkdir -p "$(dirname "$istagui_destination")"
        ${mono}/bin/mono patch-resizable-window.exe \
          "$ista_bin/ISTAGUI.exe" "$istagui_destination"
        chmod 0444 "$istagui_destination"

        # Authenticode publisher evidence is unnecessary for this immutable,
        # offline package and adds avoidable CLR startup work.
        for config in ISTAGUI.exe.config IstaServicesHost.exe.config IstaOperation.exe.config; do
          source="$ista_bin/$config"
          destination="$out/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/$config"
          test "$(grep -c '<runtime>' "$source")" -eq 1
          ! grep -q 'generatePublisherEvidence' "$source"
          mkdir -p "$(dirname "$destination")"
          sed '/<runtime>/a\    <generatePublisherEvidence enabled="false" />' \
            "$source" > "$destination"
          test "$(grep -c 'generatePublisherEvidence enabled="false"' "$destination")" -eq 1
          chmod 0444 "$destination"
        done

        test "$(sha256sum "$out/drive_c/windows/system32/mscoree.dll" | cut -d' ' -f1)" = \
          93077039e6606decda91ea85e785227e0aeecf01356f257c35fce1446b0a0c91
        test "$(sha256sum "$out/drive_c/windows/syswow64/mscoree.dll" | cut -d' ' -f1)" = \
          24d1919b63ed444f5c6629626c239ec78a5bb7a3f29b154feea03a6fb8f26148
      '';
in
runCommand "bmw-ista-wine-patches-${version}"
  {
    passthru = {
      basePackage = patchPrefix;
      overlayDependencies = [ ];
      runtimeEnvVars = { };
      inherit installedPrefix;
      isSparsePrefixOverlay = true;
    };
  }
  ''
    mkdir -p "$out"
    ln -s ${patchPrefix} "$out/basePackage"
  ''
