# BMW ISTA+ under Wine with nix-overlayfs

This flake packages the private BMW ISTA+ 4.59.40 standalone distribution with
Wine using a pinned nix-overlayfs input. It intentionally includes only the
diagnostic installer and its two required archives.

Not included:

- `SQLiteDBs RU 4.59.40.7z` (optional Russian language database)
- `4.59.40_PSdZData.7z` (optional programming data)
- `Windows.rar` (dependencies are instead represented as Nix layers)

The package is unfree and non-redistributable. Keep the source archives and
resulting store paths out of public binary caches.

## Fetch and build

The default package fetches the release through its pinned BitTorrent magnet,
checks the recursive output hash, and retains only the diagnostic installer and
its two required archives. BitTorrent availability still depends on the swarm,
and the complete roughly 39 GiB torrent must be transferred before the unused
Russian database and bundled Windows dependencies can be discarded.

Prefetch the pruned source or build ISTA directly:

```console
nix build --builders '' .#bmw-ista-torrent
nix build --builders '' .#bmw-ista
```

Each retained member is re-materialized using its pinned flat hash. This keeps
the validated installer farm and raw package identity stable, so adopting the
torrent source does not silently rebuild the 182 GiB installation.

The large extraction boundary, native .NET runtime, and Wine-specific patch
boundary are separately addressable:

```console
nix build --builders '' .#bmw-ista-installed
nix build --builders '' .#bmw-ista-dotnet48-runtime
nix build --builders '' .#bmw-ista-wine-patches
nix build --builders '' .#bmw-ista-performance-layer
```

`bmw-ista-installed` is the immutable raw prefix produced by the vendor
installer. It is about 182 GiB and does not need to be rebuilt when Wine
compatibility work changes. `bmw-ista-dotnet48-runtime` contains the separately
installed 32-bit and 64-bit Microsoft CLR/WPF runtime.

The runtime and installation inputs are deliberately separate. The current
`nix-overlayfs` input supplies Wine and wrapper improvements, while the frozen
`nix-overlayfs-build` input preserves the validated installer derivations. An
ISTA-owned Wine patch also retains the CLR's fallback for cross-apartment
`IEnterActivityWithNoLock` callbacks: Wine 11.10 implemented that callback
before its WMI interfaces had the proxy/stub support required by .NET
Framework's `System.Management` helper.

`bmw-ista-performance-layer` runs after every compatibility assembly patch. It
disables asynchronous CLR optimizer queues and creates 64-bit native images for
the four WPF framework assemblies used at startup: `WindowsBase`, `System.Xaml`,
`PresentationCore`, and `PresentationFramework`. The patched vendor assemblies
cannot safely be precompiled: NGen rejects their now-invalidated strong names,
and the package deliberately retains that verification instead of installing a
machine-wide bypass. Keeping the successful framework work as a separate
derivation avoids rebuilding the vendor installation when it changes.

`bmw-ista-wine-patches` validates the installed prefix and emits a sparse
prefix overlay containing only the compatibility changes discovered during
runtime testing:

- Wine's native `mscoree.dll` bridge extracted reproducibly from Microsoft's
  .NET 4 installer;
- the Microsoft Arial core fonts and their Windows registry declarations,
  needed by WPF/DirectWrite during main-window layout;
- an offline-mode registry setting that prevents vehicle identification from
  rejecting a VIN solely because standalone ISTA has no BMW backend
  credentials, plus a narrowly scoped assembly patch that makes offline
  validation the fallback when that newer setting is absent from the vendor
  configuration;
- settings and narrowly scoped assembly branches that suppress the early PSdZ
  programming-service and ZGW-repair startup paths, since this diagnostic-only
  package deliberately excludes PSdZ programming data and must not let vendor
  configuration re-enable those branches;
- a diagnostic-only replacement for the vendor's pre-test programming-session
  initializer, which otherwise starts the PSdZ Java service even when its own
  `avoidPsdzInitialization` parameter is set;
- an offline diagnosis-state-machine branch that skips PSdZ/KIS target-state
  calculation, plus the equivalent new-identification path, so diagnosis
  continues with the ECUs actually found through EDIABAS;
- a Wine `win8` application profile for the WebView2 subprocess and browser
  flags that disable native-window occlusion heuristics, allowing ISTA's
  embedded diagnostic documents to render after focus changes;
- seven ISTA assemblies patched deterministically with Mono.Cecil so their
  private-prefix, local named-pipe WCF endpoints do not request unsupported
  Windows SSPI authentication;
- an opt-in direct-ENET performance branch that skips secure-DoIP/S29 setup and
  ICOM device discovery only when `ISTA_DIRECT_ENET_PERFORMANCE_PROFILE=1`;
- a patch to remove the standalone build's 39-NUL suffix from interaction
  titles, which native Windows WPF hides but Wine renders as square glyphs; and
- publisher-evidence generation disabled for the three immutable managed entry
  points, avoiding unnecessary Authenticode startup work.

The final `bmw-ista` package composes those derivations with the normal
nix-overlayfs Windows runtime layers. Runtime logs, transactions, and other
per-user state are written to the persistent upper layer, not the Nix store.

Run ISTA with persistent per-user state:

```console
nix run .
```

For the included simulator, or an explicitly selected legacy direct-ENET
workflow, use the separate profile launcher:

```console
nix run .#direct-enet
```

The normal launcher never sets the performance-profile variable and retains
ISTA's original ICOM and secure-DoIP/S29 paths. Do not use the direct-ENET
profile for vehicles that require secure DoIP.

The first build needs roughly 182 GiB for the installed diagnostic dataset in
addition to the compressed source payload and Wine dependency layers.

## Simulated ENET vehicle over virtual CAN

Create a Linux virtual CAN interface, start the fixture-driven BMW ZGW/ECUs,
and exercise ENET discovery plus VIN, VCM inventory, and fault-memory UDS
requests that traverse kernel ISO-TP on `vcan0`:

```console
./scripts/setup-vcan.sh
nix run .#enet-vcan-simulator -- --log artifacts/enet-vcan.jsonl
nix run .#enet-vcan-client
```

The simulator listens for BMW HSFZ discovery on UDP 6811 and diagnostics on TCP
6801. Each diagnostic payload is sent through the kernel's CAN ISO-TP transport
from tester ID `0x6f1` to a target-aware ECU response ID before its HSFZ
response is returned. [`tests/fixtures/f30-core-diagnosis.json`](tests/fixtures/f30-core-diagnosis.json)
defines a small F30 with four logical ECUs, exact identity/fault responses, and
the ZGW's VCM ECU inventory. Functional address `0xDF` is fanned out to every
fixture ECU that supports the request, and each reply retains its physical ECU
source address. Unsupported requests receive a negative UDS
response and are retained as explicit `unsupported-request` events rather than
being silently fabricated. The JSONL receipt separates HSFZ, CAN, simulated
ECU, and unsupported-request events. Pass `--strict` to make any unsupported
request fail the simulator process at shutdown.

## Core diagnostic regression

After `vcan0` is configured, run the automated acceptance flow:

```console
./scripts/setup-vcan.sh
nix run --builders '' .#test-ista-core-diagnostics
```

The runner creates an isolated Xvfb display, Openbox session, persistent ISTA
upper layer, and simulator instance. It then drives the real ISTA UI through:

- ENET discovery and selection;
- completed offline identification of the fixture VIN;
- vehicle details and the populated F30 control-unit topology;
- information search and a rendered WebView2 diagnostic document; and
- vehicle-test fault-memory calculation.

The test combines screenshots/OCR with structured simulator and ISTA operation
logs. It also fails if the PSdZ programming service is started. Results are
written to `artifacts/core-diagnostics-<timestamp>/`; pass a directory as the
first argument to choose a stable location. `metrics.json` records main-window
visibility/readiness, vehicle identification, diagnostic-document rendering,
and vehicle-test timings in milliseconds.

For a controlled unoptimized-versus-NGen comparison, including cold and warm
persistent-prefix runs and a final WebView2 `--no-first-run` experiment, run:

```console
nix run --builders '' .#benchmark-performance
```

The five full UI cases share state only within their optimized or unoptimized
pair. Their combined machine-readable result is `comparison.json` below the
reported artifact directory. Completed cases are reusable, so an interrupted
matrix can resume without rerunning its passing cases.

The final matrix in `artifacts/performance-final/comparison.json` produced these
point measurements on this machine. Each case passed the complete simulator UI
workflow; the numbers are milliseconds and should be treated as comparative
runs rather than a general hardware benchmark.

| case | first window | main ready | identification | document | vehicle test |
| --- | ---: | ---: | ---: | ---: | ---: |
| unoptimized cold | 4017 | 13006 | 38704 | 9005 | 42912 |
| unoptimized warm | 4018 | 11082 | 41686 | 4791 | 39922 |
| optimized cold | 3015 | 11959 | 41726 | 4796 | 39913 |
| optimized warm | 3015 | 7845 | 38715 | 4804 | 39926 |
| optimized warm, `--no-first-run` | 3016 | 10107 | 41687 | 4801 | 39929 |

The retained performance layer therefore removes about one second from first
window visibility and 3.24 seconds from warm main-window readiness in this
matrix. Diagnostic-document and vehicle-test times are effectively unchanged
once their caches are warm. `--no-first-run` regressed warm readiness by 2.26
seconds and is intentionally not part of either launcher.

## Validation performed

`artifacts/performance-final/optimized-warm/result.json` records a passing
automated run used for the performance baseline. Its representative captures
show:

- `vehicle-details.png` -- VIN `WBA3A5C5XDF352534` resolved offline as a
  2012/07 US F30 328i with N20 engine and automatic transmission;
- `control-unit-tree.png` -- a populated, healthy topology containing the four
  fixture addresses, resolved by ISTA as ZGM, FEM, DME, and REM;
- `diagnostic-document.png` -- fully rendered text and images in the embedded
  WebView2 document surface; and
- `fault-memory.png` -- the vehicle test in its fault-memory phase, backed by
  `TransactionCalculateCombinedFaults.PreExecute` in the operation log.

The same final package was also launched on the native Hyprland/XWayland
desktop from a fresh upper layer; `artifacts/ista-native-final-main.png` records
the correctly rendered main window.

`artifacts/title-fix-final/result.json` records a passing run of the current
package. Its `connection-manager.png` has a clean title, and the operation log
contains no NUL bytes across all six interaction titles exercised by the run.
The screenshots otherwise show sharp, correctly spaced English WPF text with
no clipping or missing glyphs, while the WebView2 document has readable body
text and correctly rendered safety icons.

Wine still prints fontconfig parser warnings: its 2.17.1 library sees the
host's newer 2.18.2 configuration. These are noisy but did not affect the
rendered output or the measured workflow, so the launcher does not force an
alternate font configuration merely to suppress them.

The direct-ENET operation receipts contain five successful
`Authentication=None;NetworkProtocol=TCP` initializations and no
`Authentication=S29` initialization. Before the final early public-key patch,
the secure setup path consumed about 7.35 seconds before TCP initialization.
The normal launcher does not export the opt-in variable, so its original S29
and ICOM branches remain available.

The validation boundary remains deliberate. The simulator is a minimal fixture,
not a complete vehicle model: it provides only the exact responses needed for
identity, the VCM inventory, and an empty DTC result. ISTA therefore marks
unimplemented ECU jobs as non-responding. Direct simulated ENET also has no
KL15/KL30 voltage source, so later test plans that explicitly require an
ignition off/on transition cannot be completed. The core fault-memory read and
calculation finish before that physical-terminal boundary. Programming, coding,
and vehicle-changing service functions are outside this package's acceptance
scope.

FASTA, PUK, INFO logging, German fallback data, the database rule cache, GPU
acceleration, NTSYNC, and real-vehicle communication timeouts remain unchanged.
The first three produce some offline noise, but disabling them without a
complete service-plan corpus risks losing behavior or regression evidence for
little demonstrated runtime benefit. German data and rule caching are actively
used during identification, while GPU acceleration and NTSYNC are performance
features rather than overhead.

## Scope and safety

This packaging does not include Russian SQLite databases, PSdZ programming
data, or the distribution's bundled Windows dependency archive. Diagnostic
software can issue vehicle-changing commands; use the simulator first and do
not connect it to a real vehicle unless you understand the selected operation.
The vendor payload and generated store closures remain private and must not be
uploaded to a public cache.
