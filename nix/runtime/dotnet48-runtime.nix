{
  fetchurl,
  linkFarm,
  runtime,
  overlayfsLib,
}:
let
  dotnet40 = fetchurl {
    url = "https://download.microsoft.com/download/9/5/A/95A9616B-7A37-4AF6-BC36-D6EA96C8DAAE/dotNetFx40_Full_x86_x64.exe";
    hash = "sha256-ZeBkJY8uQYgWswT2Rv+eh68QHkyVUqsGS7dNKBw4ZZ8=";
  };

  dotnet48 = fetchurl {
    url = "https://download.visualstudio.microsoft.com/download/pr/7afca223-55d2-470a-8edc-6a1739ae3252/abd170b4b0ec15ad0222a809b761a036/ndp48-x86-x64-allos-enu.exe";
    hash = "sha256-lYidbePyBwwHeQrWzyAA0z2aG9/Go4FyWrgqscMU/VM=";
  };

  installers = linkFarm "dotnet48-runtime-installers" [
    {
      name = "dotNetFx40_Full_x86_x64.exe";
      path = dotnet40;
    }
    {
      name = "ndp48-x86-x64-allos-enu.exe";
      path = dotnet48;
    }
  ];
in
overlayfsLib.mkWindowsPackage {
  inherit runtime;
  pname = "dotnet48-runtime";
  version = "4.8";
  src = installers;
  packageName = "Microsoft/DotNet/Framework/Runtime_4";
  # Native .NET creates service lock files that are not safely chmod-able in
  # overlayfs's work directory after the installer exits.
  buildNamespaceMode = "direct";
  wineserverWaitTimeout = 300;

  unshareInstall =
    { session, ... }:
    ''
      install_framework() {
        local status=0

        WINEDLLOVERRIDES=fusion=b "${session.commands.wine}" "$@" || status=$?
        if [ "$status" -ne 0 ] && [ "$status" -ne 194 ]; then
          exit "$status"
        fi
        ${session.commands.wineserver} --wait
      }

      # Keep Wine's mscoree PE bridge. With new WoW64 prefixes the Microsoft
      # installers provide the native CLR but do not replace that bridge; a
      # native override then uses it to hand managed executables to the CLR.
      # Removing it leaves IL-only applications with STATUS_DLL_NOT_FOUND.

      ${session.commands.winecfg} -v winxp
      install_framework ${dotnet40} /q '/c:install.exe /q'

      "${session.commands.wine}" reg add 'HKLM\Software\Microsoft\NET Framework Setup\NDP\v4\Full' /v Install /t REG_DWORD /d 1 /f
      "${session.commands.wine}" reg add 'HKLM\Software\Microsoft\NET Framework Setup\NDP\v4\Full' /v Version /t REG_SZ /d 4.0.30319 /f
      "${session.commands.wine}" reg add 'HKLM\Software\Microsoft\.NETFramework' /v OnlyUseLatestCLR /t REG_DWORD /d 1 /f
      "${session.commands.wine}" reg add 'HKLM\Software\Wow6432Node\.NETFramework' /v OnlyUseLatestCLR /t REG_DWORD /d 1 /f

      ${session.commands.winecfg} -v win7
      install_framework ${dotnet48} /sfxlang:1027 /q /norestart

      "${session.commands.wine}" reg add 'HKCU\Software\Wine\DllOverrides' /v mscoree /t REG_SZ /d native /f
      ${session.commands.winecfg} -v win10
      ${session.commands.wineserver} --wait

      test -f "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework/v4.0.30319/clr.dll"
      test -f "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/clr.dll"
      test -f "$WINEPREFIX/drive_c/windows/Microsoft.NET/assembly/GAC_MSIL/PresentationFramework"/*/PresentationFramework.dll
      test -f "$WINEPREFIX/drive_c/windows/system32/mscoree.dll"
      test -f "$WINEPREFIX/drive_c/windows/syswow64/mscoree.dll"
    '';
}
