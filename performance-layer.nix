{
  lib,
  writeText,
  overlayfsLib,
  runtime,
  dependencies,
  version,
}:
let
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
      C:\windows\Microsoft.NET\Framework64\v4.0.30319\ngen.exe install C:\windows\Microsoft.NET\Framework64\v4.0.30319\WPF\WindowsBase.dll /NoDependencies /nologo && echo WindowsBase>>C:\ngen-success.txt || exit /b 1
      C:\windows\Microsoft.NET\Framework64\v4.0.30319\ngen.exe install C:\windows\Microsoft.NET\Framework64\v4.0.30319\System.Xaml.dll /NoDependencies /nologo && echo System.Xaml>>C:\ngen-success.txt || exit /b 1
      C:\windows\Microsoft.NET\Framework64\v4.0.30319\ngen.exe install C:\windows\Microsoft.NET\Framework64\v4.0.30319\WPF\PresentationCore.dll /NoDependencies /nologo && echo PresentationCore>>C:\ngen-success.txt || exit /b 1
      C:\windows\Microsoft.NET\Framework64\v4.0.30319\ngen.exe install C:\windows\Microsoft.NET\Framework64\v4.0.30319\WPF\PresentationFramework.dll /NoDependencies /nologo && echo PresentationFramework>>C:\ngen-success.txt || exit /b 1
      EOF
      timeout --foreground 300 \
        "${session.commands.wine}" cmd.exe /d /c 'C:\ngen-ista.cmd'

      ${session.commands.wineserver} -k 2>/dev/null || true
      timeout --foreground 30 ${session.commands.wineserver} --wait 2>/dev/null || true

      success="$WINEPREFIX/drive_c/ngen-success.txt"
      tr -d '\r' < "$success" > "$success.unix"
      mv "$success.unix" "$success"
      sed -i 's/[[:space:]]*$//' "$success"
      if [ "$(wc -l < "$success")" -ne 4 ]; then
        echo "NGen compiled fewer than the expected four WPF assemblies" >&2
        tr -d '\000' < "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/ngen.log" | tail -80 >&2
        exit 1
      fi
      grep -Fxq WindowsBase "$success" || exit 1
      grep -Fxq PresentationFramework "$success" || exit 1

      native_images="$WINEPREFIX/drive_c/windows/assembly/NativeImages_v4.0.30319_64"
      test -d "$native_images/PresentationCore" || exit 1
      rm -f "$cmdfile"

      cat > "$WINEPREFIX/ngen-receipt.txt" <<EOF
      architecture=x86_64
      framework=WindowsBase,System.Xaml,PresentationCore,PresentationFramework
      applications=skipped-invalidated-strong-name
      EOF
    '';

  passthru = {
    inherit dependencies;
  };
}
