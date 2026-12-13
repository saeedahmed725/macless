# Macless Architecture

## 1. Design Goals

1. **Eliminate Hackintosh & physical iPhone requirements** for Flutter iOS development on Windows and Linux.
2. **Stay permanently synced with both upstream repos** (`arxdeus/xcross` and `tiann/iDroid`) without merge-conflict drift.
3. **Zero external Dart runtime dependencies** so `macless` compiles cleanly into a single native `.exe`/binary on Windows, Linux, and macOS.

## 2. Three-Layer Upstream Synchronization Strategy

| Upstream | Integration Mode | How Updates Flow Into Macless |
| --- | --- | --- |
| `arxdeus/xcross` (AGPL-3.0) | **External CLI Adapter** (`cli/lib/src/adapters/xcross_adapter.dart`) | Users run `macless update` -> calls `xcross update`. Zero forked files, zero merge conflicts, clean license boundary. |
| `tiann/iDroid` (GPL-3.0) | **Official APK + Optional Patch Queue** (`patches/idroid/*.patch`) | Default flow uses the official `dev.idroid.panel` APK via exported `InstallActivity`. Optional `ikernel` patches for Flutter Debug JIT are stored as minimal unified diffs, not a fork. |
| `upstream.json` + CI | **Daily Sync Workflow** (`.github/workflows/sync-upstream.yml`) | Runs daily via GitHub Actions: checks both upstream `main` refs, runs `git apply --check` on `patches/idroid/*.patch`, opens a PR updating `upstream.json` if clean, or opens an Issue if a patch conflicts or was fixed upstream. |

## 3. End-to-End Pipeline (`macless run`)

```mermaid
flowchart LR
  A["Flutter Project (Windows/Linux)"] --> B["xcross flutter build --ipa (unsigned)"]
  B --> C["adb push + MediaStore content:// URI"]
  C --> D["dev.idroid.panel/.InstallActivity"]
  D --> E["idroid-installd (ad-hoc sign + register)"]
  E --> F["Launch App inside iDroid"]
  F --> G["ikernel loopback VM Service (127.0.0.1:PORT)"]
  G --> H["adb forward tcp:PORT tcp:PORT"]
  H --> I["flutter attach --debug-uri (Hot Reload)"]
```

### Why `adb forward` Works Without Patching `iDroid` Networking
In `tiann/iDroid`'s `kernel/bsd_net.cpp`, `listen_socket` binds TCP listeners to the loopback interface (`lo`) and `accept_socket` rejects non-loopback peers for security. Because `adb forward tcp:<port> tcp:<port>` connects directly to the Android device's `127.0.0.1` (`lo`), Flutter's Dart VM Service is reachable from the host PC without modifying `bsd_net.cpp`.

### Optional `ikernel` Patch Queue (`patches/idroid/`)
When running Flutter **Debug** (JIT) builds on `iDroid`, two potential kernel-level friction points were identified in `ikernel`:

1. **`0001-ikernel-shared-anon-exec-for-dart-jit.patch`** (`kernel/bsd.cpp`):
   `do_mmap` currently converts anonymous mappings to `MAP_SHARED` only when `MAP_JIT` is set (for JavaScriptCore). Dart VM on iOS dual-maps anonymous `PROT_EXEC` pages via `mach_vm_remap` without `MAP_JIT`; without `MAP_SHARED`, `memobj.cpp` falls back to copying pages instead of sharing them.
2. **`0002-ikernel-csops-debugged-flag.patch`** (`kernel/codesign.cpp`):
   Opt-in `IDROID_DEBUG_JIT=1` flag that sets `CS_DEBUGGED` (`0x10000000`) in `csops(CS_OPS_STATUS)` strictly for user app bundles under `/private/var/containers/Bundle/Application/`, leaving Apple system daemons untouched.

Verify both patches against any checkout of `tiann/iDroid`:
```bash
./scripts/apply-idroid-patches.sh --check /path/to/iDroid
```

## 4. Known Limitations & Planned Extensions

- **CocoaPods-only Flutter plugins:** `xcross` supports SwiftPM (`Package.swift`), Dart-only, and FFI plugins, and skips legacy `.podspec`-only plugins. Planned Phase 2: a `--hybrid-ci` mode that builds the initial Debug `Runner.app` once on GitHub Actions macOS when CocoaPods-only plugins are detected, then uses local `flutter attach` for instant Hot Reload.
- **ARM64 Docker Host Support:** Planned `IDroidDockerAdapter` targeting `ghcr.io/tiann/idroid:latest` on ARM64 Linux servers or Apple Silicon hosts, with a local loopback TCP forwarder for the Dart VM Service port.
- **Native `IDroidBackend` PR to `xcross`:** Long-term option to contribute an `IDroidBackend` implementing `xcross`'s `DeviceBackend` interface for native `xcross flutter run -d idroid` and VS Code DAP integration.
