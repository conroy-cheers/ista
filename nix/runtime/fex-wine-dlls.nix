{
  lib,
  stdenv,
  fetchurl,
  runCommand,
  cmake,
  ninja,
  python3,
  llvmMingwArm64ec,
}:
let
  version = "2610-aurora-bd0319370547";
  commit = "bd0319370547db0f8586ca1057faa6317ad28398";

  fexTarball = fetchurl {
    name = "fex-${commit}.tar.gz";
    url = "https://codeload.github.com/aurora-silicon/fex/tar.gz/${commit}";
    hash = "sha256-aqmAQ0rwcN3twrMBYlJe8rKL82bJdy6P8SCy+YiccX0=";
  };

  submodules = [
    {
      name = "cpp-optparse";
      path = "Source/Common/cpp-optparse";
      url = "https://codeload.github.com/Sonicadvance1/cpp-optparse/tar.gz/9f94388a339fcbb0bc95c17768eb786c85988f6e";
      hash = "sha256-aOa1AIkCcFF9Imq7w2EBNd4WAN3eKfRMm2jMpeKhf2A=";
    }
    {
      name = "drm-headers";
      path = "External/drm-headers";
      url = "https://codeload.github.com/FEX-Emu/drm-headers/tar.gz/3e49836995c1dcb3df709440ad2f270b569c6a5f";
      hash = "sha256-PTZThB+B6lvhoVzUtFjwSMH/+82X/MgIRUp/vnzxpVU=";
    }
    {
      name = "jemalloc";
      path = "External/jemalloc_glibc";
      url = "https://codeload.github.com/FEX-Emu/jemalloc/tar.gz/8436195ad5e1bc347d9b39743af3d29abee59f06";
      hash = "sha256-gAzAZT9bwvDtLMe7OD+O7aH/lLLonq7gzMV71fsAL+Q=";
    }
    {
      name = "range-v3";
      path = "External/range-v3";
      url = "https://codeload.github.com/ericniebler/range-v3/tar.gz/ca1388fb9da8e69314dda222dc7b139ca84e092f";
      hash = "sha256-V6b8pdYKhbhOjv7MYvDKBk5rH4m5e1EyhP5/W9Q9Ses=";
    }
    {
      name = "rpmalloc";
      path = "External/rpmalloc";
      url = "https://codeload.github.com/FEX-Emu/rpmalloc/tar.gz/ed227446afce6ff505b312bae1e10a3daaeeea39";
      hash = "sha256-8UdhzAyJdq7WaUdQhwIWYfJpaZ74KXiFtmXu1LdksIc=";
    }
    {
      name = "Vulkan-Headers";
      path = "External/Vulkan-Headers";
      url = "https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/ee2ec5fd83dafce291024683b50dc89219333076";
      hash = "sha256-33oVI4Gn/a+Y423ncWuNbW6td2dkvHbRoa75BJ0byok=";
    }
    {
      name = "vixl";
      path = "External/vixl";
      url = "https://codeload.github.com/FEX-Emu/vixl/tar.gz/6561d40650885ad24fbd0aa0cdb20ccb4808d444";
      hash = "sha256-A8qgOZDuAsbUh4E2gzLEuQGewhAa3as6op6zWbt9dlM=";
    }
    {
      name = "unordered_dense";
      path = "External/unordered_dense";
      url = "https://codeload.github.com/martinus/unordered_dense/tar.gz/3234af2c03549bc85656bfd3a86993bf1cd8aef1";
      hash = "sha256-qmjXfviEddtxC/ZHAX9cyxPO7G9V8976N+mVsEPrmQs=";
    }
    {
      name = "fmt";
      path = "External/fmt";
      url = "https://codeload.github.com/fmtlib/fmt/tar.gz/c07e2aa4b130b4fd359a1c6455a5201b17af01fa";
      hash = "sha256-4AmakDVSGylSORX64uXxs4Ip34lhkeSgRvew1VpFx9I=";
    }
    {
      name = "xxhash";
      path = "External/xxhash";
      url = "https://codeload.github.com/Cyan4973/xxHash/tar.gz/e626a72bc2321cd320e953a0ccf1584cad60f363";
      hash = "sha256-NOccCFY2+8FyZIKZbZJxnQoW5qYJeXDs8pkKJ7OCEWI=";
    }
  ];

  src = runCommand "fex-${version}-source" { } (
    ''
      mkdir -p "$out"
      tar -xzf ${fexTarball} --strip-components=1 -C "$out"
    ''
    + lib.concatMapStrings (
      sub:
      let
        archive = fetchurl {
          name = "fex-${sub.name}.tar.gz";
          inherit (sub) url hash;
        };
      in
      ''
        mkdir -p "$out/${sub.path}"
        tar -xzf ${archive} --strip-components=1 -C "$out/${sub.path}"
      ''
    ) submodules
  );
in
stdenv.mkDerivation {
  pname = "fex-wine-dlls";
  inherit version src;

  patches = [
    ../../patches/fex-cpufeatures-sysreg-fallback.patch
    ../../patches/fex-longjump-returns-twice.patch
  ];

  nativeBuildInputs = [
    cmake
    ninja
    python3
  ];

  buildInputs = [ llvmMingwArm64ec ];

  dontPatchELF = true;
  dontStrip = true;

  configurePhase = ''
    runHook preConfigure

    cmake -S Source/Windows/UnixLib -B unix -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_SYSTEM_NAME=Linux \
      -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
      -DCMAKE_CXX_COMPILER="$CXX" \
      -DCMAKE_INSTALL_PREFIX="$out" \
      -DCMAKE_INSTALL_LIBDIR=lib/wine/aarch64-unix

    export PATH="${llvmMingwArm64ec}/bin:$PATH"

    arm64ecBuiltinsArchive="$(echo ${llvmMingwArm64ec}/lib/clang/*/lib/windows/libclang_rt.builtins-aarch64.a)"
    mkdir -p ./arm64ec-builtins
    mapfile -t arm64ecBuiltinObjects < <(
      llvm-ar t "$arm64ecBuiltinsArchive" \
        | sort -u \
        | grep -E '(^chkstk\.S\.obj$|^clear_cache\.c\.obj$|ti)'
    )
    (
      cd ./arm64ec-builtins
      llvm-ar x "$arm64ecBuiltinsArchive" "''${arm64ecBuiltinObjects[@]}"
    )
    arm64ecBuiltins="$(printf '%s ' "$PWD"/arm64ec-builtins/*.obj)"
    arm64ecBuiltins="''${arm64ecBuiltins% }"

    cp Data/CMake/toolchain_mingw.cmake ./toolchain_mingw_arm64ec.cmake
    substituteInPlace ./toolchain_mingw_arm64ec.cmake \
      --replace-warn 'set(CMAKE_C_STANDARD_LIBRARIES "" CACHE STRING "" FORCE)' \
                     "set(CMAKE_C_STANDARD_LIBRARIES \"$arm64ecBuiltins\" CACHE STRING \"\" FORCE)" \
      --replace-warn 'set(CMAKE_CXX_STANDARD_LIBRARIES "" CACHE STRING "" FORCE)' \
                     "set(CMAKE_CXX_STANDARD_LIBRARIES \"$arm64ecBuiltins\" CACHE STRING \"\" FORCE)" \
      --replace-warn 'set(CMAKE_STANDARD_LIBRARIES "" CACHE STRING "" FORCE)' \
                     "set(CMAKE_STANDARD_LIBRARIES \"$arm64ecBuiltins\" CACHE STRING \"\" FORCE)"

    cmake -S . -B build_arm64ec \
      -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_TOOLCHAIN_FILE="$PWD/toolchain_mingw_arm64ec.cmake" \
      -DMINGW_TRIPLE=arm64ec-w64-mingw32 \
      -DCMAKE_INSTALL_PREFIX=/usr \
      -DCMAKE_INSTALL_LIBDIR=lib/wine/aarch64-windows \
      -DENABLE_LTO=False \
      -DENABLE_ASSERTIONS=False \
      -DENABLE_JEMALLOC_GLIBC_ALLOC=False \
      -DBUILD_TESTING=False \
      -DBUILD_FEX_LINUX_TESTS=False \
      -DBUILD_THUNKS=False \
      -DUSE_LINKER=lld \
      -DENABLE_CCACHE=False \
      -DENABLE_WERROR=False \
      -DTUNE_ARCH=generic \
      -DTUNE_CPU=none \
      -DRANGES_NATIVE=OFF \
      -DOVERRIDE_HASH=${commit} \
      -DOVERRIDE_VERSION=FEX-${version} \
      -DCMAKE_CXX_SCAN_FOR_MODULES=OFF \
      -DFMT_MODULE=OFF

    cmake -S . -B build_wow64 \
      -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_TOOLCHAIN_FILE="$PWD/Data/CMake/toolchain_mingw.cmake" \
      -DMINGW_TRIPLE=aarch64-w64-mingw32 \
      -DCMAKE_INSTALL_PREFIX=/usr \
      -DCMAKE_INSTALL_LIBDIR=lib/wine/aarch64-windows \
      -DENABLE_LTO=False \
      -DENABLE_ASSERTIONS=False \
      -DENABLE_JEMALLOC_GLIBC_ALLOC=False \
      -DBUILD_TESTING=False \
      -DBUILD_FEX_LINUX_TESTS=False \
      -DBUILD_THUNKS=False \
      -DUSE_LINKER=lld \
      -DENABLE_CCACHE=False \
      -DENABLE_WERROR=False \
      -DTUNE_ARCH=generic \
      -DTUNE_CPU=none \
      -DRANGES_NATIVE=OFF \
      -DOVERRIDE_HASH=${commit} \
      -DOVERRIDE_VERSION=FEX-${version} \
      -DCMAKE_CXX_SCAN_FOR_MODULES=OFF \
      -DFMT_MODULE=OFF

    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    cmake --build unix --parallel "$NIX_BUILD_CORES"
    export PATH="${llvmMingwArm64ec}/bin:$PATH"
    cmake --build build_arm64ec --target arm64ecfex --parallel "$NIX_BUILD_CORES"
    cmake --build build_wow64 --target wow64fex --parallel "$NIX_BUILD_CORES"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    cmake --install unix
    cmake --install build_arm64ec/Source/Windows/ARM64EC --prefix "$out"
    cmake --install build_wow64/Source/Windows/WOW64 --prefix "$out"
    test -f "$out/lib/wine/aarch64-windows/libarm64ecfex.dll"
    test -f "$out/lib/wine/aarch64-windows/libwow64fex.dll"
    test -f "$out/lib/wine/aarch64-unix/libarm64ecfex.so"
    test -f "$out/lib/wine/aarch64-unix/libwow64fex.so"
    runHook postInstall
  '';

  meta = {
    description = "FEX 2610 ARM64EC and WOW64 Wine libraries";
    homepage = "https://github.com/aurora-silicon/fex";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
  };
}
