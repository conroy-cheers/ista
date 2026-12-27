{
  fetchurl,
  runtime,
  overlayfsLib,
}:
let
  srcX64 = fetchurl {
    url = "https://download.visualstudio.microsoft.com/download/pr/10912041/cee5d6bca2ddbcd039da727bf4acb48a/vcredist_x64.exe";
    hash = "sha256-pLuncB41WuKcQDQx+HGlN4l8Nj4hXK/nBmFeJwmE8Xw=";
  };

  srcX86 = fetchurl {
    url = "https://download.visualstudio.microsoft.com/download/pr/10912113/5da66ddebb0ad32ebd4b922fd82e8e25/vcredist_x86.exe";
    hash = "sha256-U7YF0RAKsKiLhnRHu/knS1k4ElAkugH1EFqeF4o9zb0=";
  };
in
overlayfsLib.mkWindowsPackage {
  inherit runtime;
  pname = "vcrun";
  version = "2013-12.0.40664.0";
  src = srcX86;
  packageName = "vcrun2013";

  unshareInstall =
    { session, ... }:
    ''
      install_redist() {
        local status=0

        "${session.commands.wine}" "$1" /install /quiet /norestart || status=$?
        if [ "$status" -ne 0 ] && [ "$status" -ne 194 ]; then
          exit "$status"
        fi
      }

      install_redist "${srcX86}"
      install_redist "${srcX64}"
      ${session.commands.wineserver} --wait
    '';
}
