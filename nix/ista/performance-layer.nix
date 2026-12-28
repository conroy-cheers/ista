{
  lib,
  writeText,
  overlayfsLib,
  runtime,
  dependencies,
  version,
}:
let
  # The .NET installer leaves 64-bit ISTA with native images for mscorlib,
  # System and System.Core only, so every ISTA process JIT-compiles the rest of
  # the framework on each start. Precompile what ISTA's GUI, operation and
  # service processes load. Dependencies come first. ISTA's own patched
  # assemblies are not eligible: NGen enforces their invalidated strong names.
  frameworkAssemblies = [
    "System.Configuration"
    "System.Xml"
    "System.Data.SqlXml"
    "System.Numerics"
    "System.Security"
    "System.Drawing"
    "Accessibility"
    "System.Runtime.Remoting"
    "System.Windows.Forms"
    "System.Transactions"
    "System.EnterpriseServices"
    "System.Data"
    "System.Data.DataSetExtensions"
    "System.Xml.Linq"
    "SMDiagnostics"
    "System.ServiceModel.Internals"
    "System.Runtime.Serialization"
    "System.IdentityModel"
    "System.ServiceModel"
    "System.Management"
    "System.Net.Http"
    "System.ServiceProcess"
    "System.ComponentModel.Composition"
    "System.ComponentModel.DataAnnotations"
    "System.Dynamic"
    "Microsoft.CSharp"
    "System.IO.Compression"
    "System.IO.Compression.FileSystem"
    "WPF\\WindowsBase"
    "System.Xaml"
    "WPF\\UIAutomationTypes"
    "WPF\\UIAutomationProvider"
    "WPF\\PresentationCore"
    "WPF\\PresentationFramework"
    "WPF\\PresentationFramework.Aero"
    "WPF\\PresentationFramework.Classic"
    "WPF\\PresentationFramework-SystemCore"
    "WPF\\PresentationFramework-SystemData"
    "WPF\\PresentationFramework-SystemXml"
    "WPF\\WindowsFormsIntegration"
    "WPF\\System.Windows.Presentation"
  ];
  framework64 = "C:\\windows\\Microsoft.NET\\Framework64\\v4.0.30319";
  ngenCommands = lib.concatMapStringsSep "\n" (
    assembly:
    "${framework64}\\ngen.exe install ${framework64}\\${assembly}.dll /NoDependencies /nologo"
    + " && echo ${assembly}>>C:\\ngen-success.txt || exit /b 1"
  ) frameworkAssemblies;

  noop = writeText "ista-performance-layer-noop" "";
in
overlayfsLib.mkWindowsPackage {
  inherit runtime version;
  pname = "bmw-ista-performance-layer";
  src = noop;
  packageName = "BMW/ISTA performance native images";
  overlayDependencies = dependencies;
  buildNamespaceMode = "auto";
  wineserverWaitTimeout = 300;

  unshareInstall =
    { session, ... }:
    ''
      export COMPLUS_NGenUseService=0
      export COMPLUS_NGENUseService=0
      export COMPlus_NGENServiceRestrictWorkersPrivileges=0

      # dotnet48 leaves both architecture queues populated and registers both
      # optimizer services for automatic startup. This must be changed in the
      # materialized registry before the first Wine process: using reg.exe is
      # already late enough for services.exe to start the old queue.
      registry="$WINEPREFIX/system.reg"
      sed -i \
        -e '/^\[Software\\\\Microsoft\\\\.NETFramework\\\\v2\.0\.50727\\\\NGenService\\\\Roots\\\\/,/^$/d' \
        -e '/^\[Software\\\\Wow6432Node\\\\Microsoft\\\\.NETFramework\\\\v2\.0\.50727\\\\NGenService\\\\Roots\\\\/,/^$/d' \
        -e '/^\[Software\\\\Microsoft\\\\.NETFramework\\\\v2\.0\.50727\\\\NGenService\\\\Roots\]$/,/^$/ s/^"WorkPending"=dword:00000001$/"WorkPending"=dword:00000000/' \
        -e '/^\[Software\\\\Wow6432Node\\\\Microsoft\\\\.NETFramework\\\\v2\.0\.50727\\\\NGenService\\\\Roots\]$/,/^$/ s/^"WorkPending"=dword:00000001$/"WorkPending"=dword:00000000/' \
        -e '/^\[System\\\\CurrentControlSet\\\\Services\\\\clr_optimization_v4\.0\.30319_32\]$/,/^$/ s/^"Start"=dword:00000002$/"Start"=dword:00000003/' \
        -e '/^\[System\\\\CurrentControlSet\\\\Services\\\\clr_optimization_v4\.0\.30319_64\]$/,/^$/ s/^"Start"=dword:00000002$/"Start"=dword:00000003/' \
        -e '/^\[System\\\\CurrentControlSet\\\\Services\\\\edgeupdate\]$/,/^$/ s/^"Start"=dword:00000002$/"Start"=dword:00000004/' \
        -e '/^\[System\\\\CurrentControlSet\\\\Services\\\\edgeupdatem\]$/,/^$/ s/^"Start"=dword:00000003$/"Start"=dword:00000004/' \
        "$registry"
      test "$(grep -c '^"Start"=dword:00000003$' "$registry")" -ge 2
      test "$(grep -c '^"WorkPending"=dword:00000000$' "$registry")" -ge 2

      # Run every synchronous compilation within one Windows command process.
      # A separate Unix Wine client per NGen invocation waits for prefix helper
      # processes and adds roughly two minutes even when compilation is done.
      # /NoDependencies prevents recreation of the discarded global queue.
      cmdfile="$WINEPREFIX/drive_c/ngen-ista.cmd"
      cat > "$cmdfile" <<'EOF'
      @echo off
      del C:\ngen-success.txt 2>nul
      ${ngenCommands}
      EOF
      timeout --foreground 2700 \
        "${session.commands.wine}" cmd.exe /d /c 'C:\ngen-ista.cmd'

      ${session.commands.wineserver} -k 2>/dev/null || true
      timeout --foreground 30 ${session.commands.wineserver} --wait 2>/dev/null || true

      success="$WINEPREFIX/drive_c/ngen-success.txt"
      tr -d '\r' < "$success" > "$success.unix"
      mv "$success.unix" "$success"
      sed -i 's/[[:space:]]*$//' "$success"
      if [ "$(wc -l < "$success")" -ne ${toString (builtins.length frameworkAssemblies)} ]; then
        echo "NGen compiled fewer than the expected framework assemblies" >&2
        tr -d '\000' < "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/ngen.log" | tail -80 >&2
        exit 1
      fi

      native_images="$WINEPREFIX/drive_c/windows/assembly/NativeImages_v4.0.30319_64"
      # NGen shortens long directory names, so look for the images themselves.
      for image in PresentationCore System.ServiceModel System.Xml; do
        test -n "$(find "$native_images" -iname "$image.ni.dll" -print -quit)" || exit 1
      done
      rm -f "$cmdfile"

      cat > "$WINEPREFIX/ngen-receipt.txt" <<EOF
      architecture=x86_64
      framework=${lib.concatStringsSep "," frameworkAssemblies}
      applications=skipped-invalidated-strong-name
      EOF
    '';

  passthru = {
    inherit dependencies;
  };
}
