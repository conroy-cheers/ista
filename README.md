# BMW ISTA+ on Linux (Nix + Wine)

Reproducible Nix flake packaging **BMW ISTA+ 4.59.40** (diagnostic-only) for
both **`x86_64-linux`** and **`aarch64-linux`** using
[`nix-overlayfs`](https://github.com/conroy-cheers/nix-overlayfs) and **Wine
12.0-rc3**.

## Overview

- **Multi-architecture**: runs on `x86_64-linux` (Wine WoW64) and
  `aarch64-linux` (native ARM64EC Wine + FEX-Emu x86-64/WoA translation,
  including Apple Silicon Linux systems with 16 KiB host pages).
- **Compact runtime closure (~23.1 GiB vs. ~195 GiB uncompressed)**: extracts
  the distribution natively on Linux without running the Windows installer,
  transcodes oversized diagnostic media (`mozjpeg` / `libx264`), prunes unused
  PSdZ programming data, and mounts `SQLiteDBs` and diagnostic data trees
  directly via read-only **DwarFS** images outside the Wine prefix.
- **Desktop-ready**: hardware-accelerated WebView2 document rendering over
  ANGLE's direct Vulkan backend, flicker-free WPF chrome, and a resizable /
  tileable frameless main window.
- **Persistent per-user state**: runtime logs, transactions, and settings live
  in `$XDG_DATA_HOME/BMW/ISTA` via `nix-overlayfs` rather than mutating the Nix
  store.
- **End-to-end verification**: includes a fixture-driven ENET/HSFZ-to-vCAN
  ISO-TP vehicle simulator and an automated headless UI regression suite.

### Scope

This flake intentionally packages **diagnostics and workshop documentation
only**. The following optional payloads from the upstream release are excluded:

- `4.59.40_PSdZData.7z` (ECU programming / flashing data)
- `SQLiteDBs RU 4.59.40.7z` (optional Russian language database)
- `Windows.rar` (replaced by declarative Nix/Wine dependency layers)

> **Copyright & redistribution notice:** This repository contains **only**
> original Nix build recipes, Wine/FEX source patches, interoperability patch
> scripts, and a clean-room ENET/vCAN test harness. It **does not contain,
> host, or redistribute** any BMW ISTA+ binaries, databases, documentation, or
> Microsoft Windows/redistributable software. See
> [Copyright, redistribution & licensing](#copyright-redistribution--licensing)
> below.

---

## Quick start

### Requirements

- Nix with flakes enabled
- FUSE 3 (`fusermount3`) for overlayfs and DwarFS runtime mounts
- A Vulkan ICD (hardware driver such as Mesa/RADV/ANV/Aurora, or Lavapipe)
- Sufficient disk space for the initial build (~39 GiB BitTorrent download plus
  working space during native extraction, transcoding, and DwarFS packing; once
  garbage-collected, the runtime closure is **~23.1 GiB**)

### Launch ISTA

```console
nix run .
```

Per-user state is stored under `${XDG_DATA_HOME:-$HOME/.local/share}/BMW/ISTA`.

For the included ENET simulator or legacy direct-ENET connections that do not
use secure DoIP / S29 authentication, an opt-in launcher skips ICOM discovery
and S29 setup:

```console
nix run .#direct-enet
```

The default launcher (`nix run .`) leaves ISTA's original ICOM and
secure-DoIP/S29 paths intact. Do not use `.#direct-enet` on vehicles requiring
secure DoIP.

---

## Architecture & storage footprint

Instead of running the Windows installer inside a ~182 GiB Wine prefix, the
build extracts the distribution directly on Linux and separates immutable
application files, compressed diagnostic assets, compatibility patches, and
runtime Wine layers:

| Layer / derivation | Size (self / closure) | Role |
| --- | ---: | --- |
| `bmw-ista.appSlim` (`nix/ista/app-slim.nix`) | 656 MiB / 656 MiB | Core ISTA binaries and UI assets (with `PSdZ/` pruned) |
| `bmw-ista.appdataDwarfs` | 342 MiB / 342 MiB | Read-only DwarFS image for `Ecu`, `Testmodule`, `IDESModule` |
| `bmw-ista.sqlitedbsDwarfs` | 16.1 GiB / 16.1 GiB | Transcoded (`mozjpeg`/`libx264`) and decrypted SQLiteDBs packed into DwarFS |
| `ista-wine` (Wine 12.0-rc3) | 1.0 GiB / 2.3 GiB | Stripped Wine runtime (`-O2 -g0`, `CROSSDEBUG=none`) |
| `bmw-ista.winePatches` | sparse overlay | Mono.Cecil IL patches, `mscoree.dll`, Arial fonts, registry keys |
| `bmw-ista.performanceLayer` | NGen overlay | 64-bit native images for .NET and WPF framework assemblies |
| **`bmw-ista` (default)** | **35.6 KiB / ~23.1 GiB** | Final composed launcher and runtime closure (`x86_64-linux`) |

### Performance

Measured with the UI regression suite below on `x86_64-linux`, against the
simulated F30, at least two runs each. Times come from ISTA's own logs:

| Operation | Without the performance changes | With them |
| --- | ---: | ---: |
| Identification | 24.9–27.6 s | 4.6–5.5 s |
| Vehicle test | 35.3–35.4 s | 10.1–10.6 s |
| Starting the operation process | 3.4–3.5 s | 2.0 s |

The changes are HSFZ protocol selection, plain and indexed lookup databases,
the bounded VIN range lookup, and precompiled framework assemblies. The HSFZ
part applies only to direct-ENET vehicles that ISTA discovers as HSFZ. Real
vehicles have more control units than the simulator, so expect different
absolute times.

### Build pipeline

1. **Source fetch (`bmw-ista.torrentBundle`)**: fetches the pinned BitTorrent
   magnet, verifies the recursive output hash, and retains only the diagnostic
   installer and its two required archives.
2. **Native extraction (`nix/ista/extract.nix`)**: unpacks the Inno Setup
   payload and `7z` archives natively on Linux, separating the application tree
   from raw `SQLiteDBs`.
3. **Media transcoding (`nix/ista/streamdb-transcoded.nix`)**: re-encodes
   oversized PNG, GIF, and AVI blobs inside `streamdataprimitive_*.sqlite`
   using a custom C/libpng/mozjpeg tool (`tools/png2mozjpeg.c`) and `ffmpeg`
   (`libx264`), preserving database schemas and visual clarity while
   substantially reducing image/video payload size.
4. **Lookup databases (`nix/ista/lookupdbs-plain.nix`)**: rewrites the
   RC4-encrypted `DiagDocDb` and `ConWoyDb` as plain SQLite and adds the lookup
   indexes the vendor schema lacks (`tools/diagdoc-indexes.sql`). Encrypted
   pages barely compress and cost a CryptoAPI call per read. ISTA opens plain
   databases through its own `IsDatabaseEncrypted` settings. The password is
   derived during the build from ISTA's own entry assembly and is not recorded
   here; the resulting databases are readable by any user of the local store.
5. **DwarFS packing (`nix/ista/sqlitedbs-dwarfs.nix`,
   `nix/ista/appdata-dwarfs.nix`)**:
   packs `SQLiteDBs` and `Ecu`/`Testmodule`/`IDESModule` into read-only DwarFS
   images mounted on demand at launch and unmounted on exit.
6. **Compatibility overlay (`nix/ista/wine-patches.nix`)** and **NGen
   performance layer (`nix/ista/performance-layer.nix`)**: layered
   independently so compatibility or launcher updates do not rebuild the large
   extracted/compressed datasets.

### Pinned data outputs

`appSlim`, `appdataDwarfs`, and `sqlitedbsDwarfs` are fixed-output derivations,
pinned by hash in `nix/ista/default.nix`. They hold no architecture-specific
code of ours, so `x86_64-linux` and `aarch64-linux` use the same store paths.
Build them on one machine and copy them to the others:

```console
nix copy --to ssh://HOST \
  $(nix build --no-link --print-out-paths \
    .#bmw-ista.appSlim .#bmw-ista.appdataDwarfs .#bmw-ista.sqlitedbsDwarfs)
```

Copy only between your own machines; see
[Copyright, redistribution & licensing](#copyright-redistribution--licensing).

Each output's name contains a hash of the recipe files that produce it, so
editing one of those files, even a comment, forces a rebuild instead of
silently reusing the old data. To change a recipe:

1. Edit it and set that output's `hash` to `lib.fakeHash`.
2. Build it, for example `nix build .#bmw-ista.sqlitedbsDwarfs`. The build
   ends with a hash mismatch that prints the real hash after `got:`.
3. Put that hash in `nix/ista/default.nix`. Nix keeps the finished output, so
   this does not build it again.

A tool update in `flake.lock` does not change the names. After updating the
encoders or DwarFS, set the hashes to `lib.fakeHash` to rebuild with them.

The media encoders are configured to give the same bytes on both architectures:
mozjpeg and x264 are built with `-fno-fast-math -ffp-contract=off`, x264 runs
with `cpu-independent=1`, and mozjpeg is built without SIMD.
Videos that do not decode cleanly keep their original data. Builds on both
architectures have been compared for everything except the full set of converted
images, so an `aarch64-linux` rebuild of `sqlitedbsDwarfs` could still report a
hash mismatch. Copying the finished output is unaffected.

---

## Compatibility & desktop integration

### Managed assembly patches (`tools/patch-*.cs`)

Deterministic `Mono.Cecil` patches are applied in `nix/ista/wine-patches.nix`
without mutating the upstream extraction layer:

- **Named-pipe WCF security (`patch-named-pipe-security.cs`)**: disables
  unsupported Windows SSPI negotiation on private local named-pipe endpoints
  across ISTA's host/service assemblies.
- **Offline VIN validation (`patch-offline-vin-validation.cs`)**: falls back to
  offline VIN resolution when standalone ISTA has no BMW backend credentials.
- **Diagnostic-only startup (`patch-diagnostic-only-defaults.cs`,
  `patch-offline-state-machine.cs`)**: prevents ISTA from starting the absent
  PSdZ Java service or ZGW repair/KIS target-state calculation, continuing
  diagnosis with ECUs discovered via EDIABAS.
- **Opt-in direct-ENET fast path (`patch-direct-enet-performance.cs`)**: skips
  ICOM discovery and secure-DoIP/S29 setup only when
  `ISTA_DIRECT_ENET_PERFORMANCE_PROFILE=1` (used exclusively by
  `.#direct-enet`).
- **HSFZ protocol selection (`patch-hsfz-protocol.cs`)**: tells EDIABAS which
  protocol a direct-ENET vehicle speaks once ISTA has discovered it.
  Otherwise EDIABAS probes for both HSFZ and DoIP before every connect, waits
  out the whole probe window even if the vehicle has answered, and reconnects
  after each functional job. DoIP, ICOM, and S29 connections are unchanged.
- **VIN range lookup (`patch-vin-range-query.cs`)**: bounds a lookup that
  otherwise reads millions of rows, without changing which rows match.
- **Interaction dialog titles (`patch-interaction-titles.cs`)**: strips the
  standalone build's 39-NUL title suffix, which native Windows WPF hides but
  Wine renders as square glyphs.
- **Resizable & tileable window (`patch-resizable-window.cs`)**: overrides
  `MainWindow.xaml`'s `ResizeMode="NoResize"` with `ResizeMode.CanResize` and
  relaxes `MinWidth`/`MinHeight` to `400×300` (while keeping the initial
  `1024×823` size), allowing arbitrary resizing and tiling under WMs such as
  Hyprland while keeping ISTA's frameless chrome.

### Rendering & graphics

- **WebView2 on ANGLE Vulkan**: passes
  `--use-gl=angle --use-angle=vulkan --disable-direct-composition` (plus
  occlusion/background-throttling flags) to WebView2 139. Using ANGLE's native
  Vulkan backend bypasses WineD3D D3D11→Vulkan translation entirely, gives
  hardware-accelerated OpenGL ES 3.2 rendering, and avoids Wine's `d3d11`
  `CheckFormatSupport` 8× MSAA requirement that otherwise causes ANGLE D3D11 to
  report `GL_MAX_SAMPLES=0` and crash Skia on 4×-MSAA GPUs (such as Apple
  Silicon).
- **WPF software chrome**: sets
  `HKCU\Software\Microsoft\Avalon.Graphics\DisableHWAcceleration = 1` so WPF's
  D3D9 partial-present path does not black out window chrome surrounding
  embedded WebView2 child surfaces on Vulkan/XWayland compositors.
- **Fonts & .NET**: bundles Microsoft Arial core fonts with Windows registry
  entries (required by WPF/DirectWrite), extracts Microsoft's native
  `mscoree.dll`, disables `generatePublisherEvidence` for offline startup
  speed, and precompiles (`NGen`) the 64-bit .NET and WPF framework assemblies
  that ISTA's processes load in `nix/ista/performance-layer.nix`. The .NET
  installer leaves most of them to be JIT-compiled on every process start.
  ISTA's patched assemblies are not precompiled, because NGen rejects their
  invalidated strong names.

### Wine & ARM64 (`aarch64-linux`) notes

Both architectures build **Wine 12.0-rc3** (`nix/runtime/wine.nix`) with
`-O2 -g0` / `CROSSDEBUG=none` and carry
`patches/wine-dotnet-context-callback-fallback.patch` (retaining the CLR
cross-apartment fallback for WMI/`System.Management`).

On `aarch64-linux`:

- Builds native **ARM64EC Wine** paired with **FEX-Emu WoA DLLs**
  (`nix/runtime/fex-wine-dlls.nix`) and minimal targeted fixes:
  - `patches/wine-arm64x-basereloc-fix.patch`
  - `patches/wine-arm64ec-worklist-fallback.patch`
  - `patches/wine-arm64ec-rpcrt4-delayimport-fix.patch`
  - `patches/fex-cpufeatures-sysreg-fallback.patch`
  - `patches/fex-longjump-returns-twice.patch`
- Wraps `bin/.wine` and `bin/wineserver` with an opportunistic `user4k-exec`
  launcher (`PR_SET_MEM_MODEL_4K` / `user4k` on 16 KiB-page Linux kernels such
  as Apple Silicon / Aurora Linux, falling through transparently on standard
  4 KiB-page kernels).

---

## Flake outputs

### Apps

| App | Description |
| --- | --- |
| `.#default` | Launch BMW ISTA+ with persistent per-user state |
| `.#direct-enet` | Launch ISTA+ with the direct-ENET fast-path profile |
| `.#enet-vcan-simulator` | Start the fixture-driven BMW ENET/HSFZ ↔ vCAN ISO-TP simulator |
| `.#enet-vcan-client` | Smoke-test client exercising discovery, VIN, VCM, and DTC queries |
| `.#test-ista-core-diagnostics` | Run the full 7-check automated UI + simulator regression suite |
| `.#benchmark-performance` | Run the cold/warm NGen vs. unoptimized benchmark matrix |

### Packages

| Package | Description |
| --- | --- |
| `.#default` / `.#bmw-ista` | BMW ISTA+ 4.59.40 diagnostic launcher |
| `.#bmw-ista-direct-enet` | Direct-ENET fast-path launcher |
| `.#ista-wine` | Wine 12.0-rc3 runtime (`x86_64` WoW64 or `aarch64` ARM64EC + FEX) |
| `.#bmw-standard-tools` | Extracted BMW Standard Tools (`nix/standard-tools.nix`) |
| `.#bmw-standard-tools-ncsexper` | Extracted NCS Expert & NCS Dummy binaries |
| `.#enet-vcan-simulator` / `.#enet-vcan-client` | ENET/HSFZ ↔ vCAN simulator and client |
| `.#test-ista-core-diagnostics` / `.#benchmark-ista-performance` | Headless UI regression and benchmark runners |

Intermediate ISTA pipeline derivations remain addressable via `passthru` when
debugging or iterating on a single stage (for example
`nix build .#bmw-ista.sqlitedbsDwarfs`, `.#bmw-ista.winePatches`,
`.#bmw-ista.extracted`, `.#bmw-ista.appSlim`, `.#bmw-ista.appdataDwarfs`).

---

## Simulated ENET vehicle & E2E testing

### Virtual CAN simulator

The simulator bridges BMW HSFZ discovery (UDP `6811`) and diagnostics (TCP
`6801`) onto a Linux `vcan0` interface using kernel CAN ISO-TP (`0x6F1` tester
ID to ECU physical/functional addresses). The fixture
[`tests/fixtures/f30-core-diagnosis.json`](tests/fixtures/f30-core-diagnosis.json)
models a 2012/07 US F30 328i (N20) with four ECUs (`ZGM`, `FEM`, `DME`, `REM`).

```console
./scripts/setup-vcan.sh
nix run .#enet-vcan-simulator -- --log artifacts/enet-vcan.jsonl
nix run .#enet-vcan-client
```

Pass `--strict` to `enet-vcan-simulator` to fail at shutdown if any unsupported
UDS request is observed. Unit tests for the simulator run via:

```console
nix flake check
```

### Automated UI regression suite

After bringing up `vcan0`, run the full headless acceptance test:

```console
./scripts/setup-vcan.sh
nix run .#test-ista-core-diagnostics
```

The harness spawns an isolated Xvfb display, Openbox session, clean persistent
prefix, and simulator instance, then drives the real ISTA UI and asserts:

1. ENET discovery and connection selection
2. Offline VIN identification (`WBA3A5C5XDF352534`)
3. Control-unit topology (`ZGM`, `FEM`, `DME`, `REM`)
4. Embedded WebView2 diagnostic document rendering
5. Vehicle-test fault-memory calculation
6. NUL-free interaction dialog titles
7. No PSdZ programming service startup

Screenshots, OCR captures, operation logs, `result.json`, and `metrics.json`
are written to `artifacts/core-diagnostics-<timestamp>/` (or a custom directory
passed as the first argument).

---

## Copyright, redistribution & licensing

### What this repository distributes

This repository distributes **only** original packaging and interoperability
code authored for running BMW ISTA+ on Linux:

- Declarative Nix build expressions (`*.nix`, `flake.lock`)
- Open-source patches for Wine and FEX-Emu (`patches/*.patch`)
- Small standalone C/C# build-time helpers (`tools/*.c`, `tools/*.cs`) that
  perform clean-room interoperability transformations (e.g. disabling
  unsupported Wine SSPI pipe negotiation, relaxing window resize flags,
  re-encoding media)
- A clean-room ENET/HSFZ ↔ vCAN ISO-TP simulator and automated UI test suite
  (`scripts/`, `tests/`)

### What this repository does *not* distribute

This repository **does not include, store, mirror, or redistribute** any
copyrighted third-party binaries, installers, SQLite databases, service
documentation, fonts, or runtime libraries from BMW AG, Microsoft Corporation,
or any other proprietary vendor.

- External proprietary inputs (BMW ISTA+, BMW Standard Tools, Microsoft .NET
  Framework, Visual C++ runtimes, WebView2, Core Fonts) are referenced solely
  by content-addressed identifiers (URLs / BitTorrent infohashes / SHA-256
  checksums) in the Nix expressions and are fetched directly by the end user's
  machine at build time.
- The local runtime interoperability patches (`tools/patch-*.cs`) are applied
  locally on the user's machine during build for Linux/Wine compatibility; no
  patched proprietary binaries are committed to or distributed from this
  repository.
- Because **built Nix store outputs** on your machine *do* incorporate those
  unfree third-party files, you are responsible for ensuring your acquisition
  and use of them complies with applicable licenses and local law, and you must
  **never** upload fetched archives or built store paths to a public Nix binary
  cache.

### License

The original files in this repository are licensed under the
[MIT License](LICENSE), except `patches/wine-*.patch`, which are licensed under
`LGPL-2.1-or-later` to match upstream Wine (`patches/fex-*.patch` are `MIT` to
match upstream FEX-Emu). Built Nix derivations containing BMW or Microsoft
payloads are marked `lib.licenses.unfree` and are not redistributable.

### Trademarks & affiliation

This project is an independent, unofficial packaging effort and is **not**
affiliated with, endorsed by, or sponsored by BMW AG or Microsoft Corporation.
BMW, MINI, ISTA, Windows, .NET, and WebView2 are trademarks or registered
trademarks of their respective owners.

## Safety & disclaimer

Diagnostic software can send commands that alter vehicle state. Validate your
setup against the virtual CAN simulator first, and do not connect to a real
vehicle unless you understand the procedure you are running. Programming,
coding, and flashing are intentionally out of scope for this package.
