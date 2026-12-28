{
  lib,
  stdenvNoCC,
  mono,
  python3,
  sqlite,
  appSlim,
  sqlitedbsRaw,
  version,
}:
# DiagDocDb and ConWoyDb ship RC4-encrypted: every page read goes through
# Wine's CryptoAPI, and the image cannot compress them. ISTA supports plain
# databases through its own settings (see wine-patches.nix), so store them
# plain and add the lookup indexes the vendor schema lacks.
stdenvNoCC.mkDerivation {
  pname = "bmw-ista-lookupdbs-plain";
  inherit version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  allowSubstitutes = false;
  preferLocalBuild = true;

  nativeBuildInputs = [
    mono
    (python3.withPackages (ps: [ ps.numpy ]))
    sqlite
  ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"

    # The password is the strong-name token of ISTA's own entry assembly.
    # Derive it here so it never needs to be recorded in this repository.
    ista_gui=${lib.escapeShellArg "${appSlim}/drive_c/Program Files/BMW/ISPI/TRIC/ISTA/TesterGui/bin/Release/ISTAGUI.exe"}
    sn -T "$ista_gui" \
      | sed -n 's/^Public Key Token: *\([0-9A-Fa-f]\{16\}\).*/\1/p' \
      | tr 'a-f' 'A-F' > password
    if [ "$(tr -d '\n' < password | wc -c)" -ne 16 ]; then
      echo "error: could not read the public key token of ISTAGUI.exe" >&2
      exit 1
    fi

    for db in DiagDocDb ConWoyDb; do
      python3 ${../../tools/decrypt-sds-rc4.py} password \
        ${lib.escapeShellArg "${sqlitedbsRaw}"}/"$db.sqlite" "$out/$db.sqlite"
    done

    {
      echo 'PRAGMA journal_mode=OFF;'
      echo 'PRAGMA synchronous=OFF;'
      echo 'PRAGMA cache_size=-1000000;'
      cat ${../../tools/diagdoc-indexes.sql}
    } | sqlite3 -bail "$out/DiagDocDb.sqlite"

    for db in DiagDocDb ConWoyDb; do
      sqlite3 -readonly "$out/$db.sqlite" 'PRAGMA quick_check;' > "$db.check" &
    done
    wait
    for db in DiagDocDb ConWoyDb; do
      if [ "$(cat "$db.check")" != ok ]; then
        echo "error: $db.sqlite failed quick_check:" >&2
        head -n 20 "$db.check" >&2
        exit 1
      fi
    done

    runHook postInstall
  '';

  meta = {
    description = "Plain, indexed lookup databases for BMW ISTA+ ${version}";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    hydraPlatforms = [ ];
  };
}
