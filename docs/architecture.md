# Macless Architecture

## 1. Design Goals

1. **Eliminate Mac, Hackintosh, and physical iPhone requirements** for Flutter iOS development on Windows and Linux.
2. **Work out-of-the-box against unmodified upstreams** (`arxdeus/xcross` CLI and the official `tiann/iDroid` APK) without hard forks or merge-conflict drift.
3. **Zero external runtime dependencies:** `macless` compiles cleanly with standard Dart 3 libraries into a single native binary; `macless-sim.exe` compiles cleanly against standard Windows system DLLs (Win32 + Direct2D + DirectWrite + WIC).

## 2. Three-Layer Upstream Synchronization Strategy

| Upstream | Integration Mode | How Updates Flow Into Macless |
| --- | --- | --- |
| `arxdeus/xcross` (AGPL-3.0) | **External CLI Adapter** (`cli/lib/src/adapters/xcross_adapter.dart`) | Users run `macless update` → calls `xcross update`. Zero forked files, zero merge conflicts, clean license boundary. |
| `tiann/iDroid` (GPL-3.0) | **Official APK + Debug-only `dyld` Shim** (`shim/MaclessDebugShim.m`) | Works against stock unmodified `dev.idroid.panel` APK via `InstallActivity` and port `27042`. Optional reference `ikernel` diffs live under `patches/idroid/`. |
| `upstream.json` + CI | **Daily Sync Workflow** (`.github/workflows/sync-upstream.yml`) | Checks both upstream `main` refs daily and validates `patches/idroid/*.patch`. |

## 3. End-to-End Debug & Hot Reload Pipeline (`macless run`)

```mermaid
flowchart LR
  A["Flutter Project (Windows/Linux)"] --> B["xcross flutter build --debug (.app)"]
  B --> C["DebugShimInjector: MachOInjector + IpaPackager"]
  C --> D["adb push + Android 10-17 MediaStore content:// URI"]
  D --> E["dev.idroid.panel/.InstallActivity -> idroid-installd"]
  E --> F["Launch App inside iDroid (ARM64 Dart JIT)"]
  F --> G["Dart VM Service on loopback 127.0.0.1:8888"]
  G --> H["adb forward tcp:8888 tcp:8888"]
  H --> I["flutter attach --debug-uri (Hot Reload ~300ms)"]
```

### Zero-Patch Flutter Debug JIT (`shim/MaclessDebugShim.m`)
Instead of modifying `iDroid`'s `ikernel`, `macless` compiles `MaclessDebugShim.m` once against the installed `xcross` Darwin SDK (cached in `%LOCALAPPDATA%\macless\shim-cache`) and injects `LC_LOAD_DYLIB @rpath/libMaclessDebugShim.dylib` into `Runner` via pure-Dart `MachOInjector` (`--debug` builds only; never injected into `--profile` or `--release`):

1. **`sysctl(CTL_KERN, KERN_PROC, KERN_PROC_PID)` interposer:** Sets `P_TRACED (0x800)` in `kinfo_proc.kp_proc.p_flag` (LP64 offset 32), satisfying Flutter's iOS 14+ tooling check.
2. **`mmap` + `vm_remap` interposers:** Ensures anonymous executable mappings are `MAP_SHARED | MAP_JIT` and promotes private executable pages before `vm_remap` so stock `iDroid`'s `memobj.cpp:share_range()` shares physical pages via `vm::share_at` (`mremap`) across Dart JIT RX/RW aliases.
3. **`thread_swap_exception_ports` / `thread_set_exception_ports` interposers:** Falls back to `KERN_SUCCESS` (`masksCnt = 1`) when `ikernel` returns `MIG_BAD_ID` during Dart VM's `VirtualMemory` dual-mapping probe.
4. **`_NSSwiftProcessInfo.arguments` swizzle:** Swizzles `arguments` on `object_getClass([NSProcessInfo processInfo])` to append `--vm-service-port=8888 --disable-service-auth-codes`, allowing deterministic HTTP `/getVM` polling over `adb forward` without scraping `logcat`.

### Why `adb forward` Works Without Patching `iDroid` Networking
In `tiann/iDroid`'s `kernel/bsd_net.cpp`, guest TCP listeners bind on the Android host's loopback interface (`127.0.0.1`). Because `adb forward tcp:8888 tcp:8888` connects directly to the device's `127.0.0.1`, Flutter's Dart VM Service is reachable immediately from Windows/Linux.

## 4. Direct iOS-Only Simulator Display Pipeline (`macless panel`)

```mermaid
flowchart LR
  A["ikernel panel link (127.0.0.1:27042, RGBA8888)"] --> B["On-device MaclessRelay DEX (port 27045)"]
  B -->|"Strided Fast/HD/Full Turbo JPEG"| C["macless-sim.exe (Win32 + Direct2D + WIC)"]
  C -->|"Dedicated IDNP=1 socket (port 27042, <2ms)"| A
```

- **Display path:** `MaclessRelay` (a `9.9 KB` DEX embedded in `cli/lib/src/panel/relay_dex.dart` and launched via `app_process`) subsamples raw `11.85 MB` RGBA8888 frames directly into strided `390×844` / `585×1266` / `1170×2532` JPEG packets (~25–55 KB) over USB.
- **Input path:** `macless-sim.exe` opens a second TCP connection to `27042`, sends `IDNP=1` so `ikernel` suppresses frames on that socket, and streams `IDTC` touch and `IDKY` HID key packets at `<2 ms` latency.
- **Live 30 FPS note:** While `dev.idroid.panel` is visible on the phone screen (`display_out_->showing() == true`), `ikernel` skips live port `27042` notifications during animations; backgrounding `iDroid` on Android switches `ikernel` to continuous live 30 FPS output on port `27042`.

## 5. Known Limitations & Planned Extensions

- **CocoaPods-only Flutter plugins:** `xcross` supports SwiftPM (`Package.swift`), Dart-only, and FFI/native-asset plugins; legacy `.podspec`-only plugins require SwiftPM migration or macOS builds.
- **Linux/macOS native Simulator binary:** Currently Windows ships the native Win32/Direct2D `macless-sim.exe`, while Linux/macOS use `macless panel --web`.
- **ARM64 Docker Host Support:** Planned `IDroidDockerAdapter` targeting `ghcr.io/tiann/idroid:latest` on ARM64 Linux servers.
