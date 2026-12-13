# AGENT.md — Macless Project Context & Continuation Guide

> **Purpose:** Complete technical context, architectural decisions, upstream audit findings, current build status, and exact continuation plan so development can resume seamlessly on **Windows** (or any machine) with any agent or contributor.
> **Last Updated:** 2026-12-13

---

## 1. Project Identity & Vision

- **Project Name:** `Macless`
- **CLI Binary:** `macless` (`macless.exe` on Windows)
- **Language:** Dart 3 (`sdk: ^3.5.0`, **zero external runtime dependencies** — compiles to a single native executable via `dart compile exe`).
- **Core Goal:** Completely eliminate the need for **macOS, Hackintosh, and a physical iPhone** when developing, running, and hot-reloading Flutter iOS apps on Windows (and Linux).

### Long-Term Multi-Phase Vision
| Phase | Runtime Target | Build Engine | Developer Experience |
| --- | --- | --- | --- |
| **Phase 1 (Current MVP)** | ARM64 Android phone running `tiann/iDroid` (connected via USB `adb` + `scrcpy`) | Native Windows/Linux via `arxdeus/xcross` (no WSL, no VM, no Mac) | `macless run --mirror` builds unsigned `.ipa`, installs onto `iDroid`, mirrors screen, and attaches `flutter attach` Hot Reload. |
| **Phase 2 (Direct Window, No Phone)** | `iDroid` Docker (`ghcr.io/tiann/idroid:latest`) natively on **Windows ARM64 (Snapdragon + WSL2)** OR on a **remote ARM64 Linux host** | Same (`xcross`) + optional `--hybrid-ci` fallback for CocoaPods-only plugins | Direct iPhone window on Windows desktop (`panel.py` / web-panel) without an Android phone. |
| **Phase 3 (Direct Local on x86-64 Windows — R&D)** | Full-system ARM64 Linux 6.x VM (`qemu-system-aarch64`, NOT `qemu-user`) running `ikernel` locally on Intel/AMD Windows | Same (`xcross`) | Evaluate whether full-system ARM64 VM achieves usable FPS so Intel/AMD Windows PCs can run iOS locally with zero external hardware. |

---

## 2. Developer Environment Context

- **Origin machine:** Hackintosh (`x86_64`, macOS 26.5.2, Flutter `3.44.2` / Dart 3.5+).
- **Target machine:** Windows (`x86_64`) on the same PC (goal is to stop using Hackintosh).
- **Critical hardware constraint:** `tiann/iDroid` runs unmodified ARM64 iOS binaries natively on ARM64 Linux using `seccomp` (`Linux 5.13+` or `5.10 GKI` with PAC backport, `LSE atomics`, `8GB+ RAM`, `50GB+ free storage`).
  - `iDroid` Docker **cannot** run on `x86_64` hosts under `qemu-user` because `seccomp` fails under user-mode emulation.
  - On `x86_64` Windows/Hackintosh, `iDroid` must run on an **ARM64 Android phone** (Phase 1), a **remote ARM64 Linux server** (Phase 2), or a **full-system ARM64 Linux VM** (Phase 3 R&D).
- **Local reference clones** (kept *outside* `macless/` — NEVER vendor them into `macless/`):
  - `../iDroid` (`https://github.com/tiann/iDroid`)
  - `../xcross` (`https://github.com/arxdeus/xcross`)

---

## 3. Direct Source-Code Audit Findings (Verified Facts)

### A. `tiann/iDroid` Audit (commit `1400566154c8f3b552c21284d4f996056ca09db2`, GPL-3.0-or-later)
- **Firmware:** Boots unmodified **iOS 27** (`iPhone14,7`) user-space via `ikernel` (`tools/fwprep/install.go:54-57`).
- **Flutter Compatibility:**
  - Flutter black-screen bug fixed in v0.5 (`KNOWN-ISSUES.md:33`, issue `#341`).
  - `kernel/bsd.cpp:338-353` automatically rewrites inline `mrs xN, tpidrro_el0` instructions for loaded app frameworks/dylibs (`Flutter.framework`, `App.framework`).
  - `ikernel` already supports `MAP_JIT`, `mprotect` (RW↔RX), and dual-mapping via `mach_vm_remap` for JavaScriptCore (`tests/guest/remapshare.c:75-84`).
- **Two Potential Flutter Debug (JIT) Blockers Identified in `ikernel` (Patches Prepared):**
  1. **`kernel/bsd.cpp:325-327` + `kernel/memobj.cpp:1405-1408`:**
     `do_mmap` only converts anonymous mappings to `MAP_SHARED` when `MAP_JIT` is set. Dart VM on iOS does **not** pass `MAP_JIT` (it gates `MAP_JIT` to macOS desktop only). If Dart VM allocates private anonymous `PROT_EXEC` memory and dual-maps it via `mach_vm_remap`, `memobj.cpp:1407` rejects sharing (`(mi.prot & PROT_EXEC)`) and falls back to copying, leaving the RX code view empty.
     - **Fix:** `patches/idroid/0001-ikernel-shared-anon-exec-for-dart-jit.patch` (1 line in `kernel/bsd.cpp:327`).
  2. **`kernel/codesign.cpp:274-280` + `kernel/bsd_sysctl.cpp:297`:**
     `csops(CS_OPS_STATUS)` returns platform flags **without `CS_DEBUGGED` (`0x10000000`)**, and `KERN_PROC_PID` returns `P_LP64` without `P_TRACED`.
     - **Fix:** `patches/idroid/0002-ikernel-csops-debugged-flag.patch` (opt-in via `IDROID_DEBUG_JIT=1`, scoped strictly to `/private/var/containers/Bundle/Application/` so Apple system daemons are untouched).
  - *Note:* If modern Flutter uses its Dart bytecode interpreter fallback on iOS 26/27 instead of JIT, Debug mode may work even without these patches — **must be empirically tested in Phase 1!**
- **Networking & `flutter attach` Hot Reload (`kernel/bsd_net.cpp:693-738`):**
  - `listen_socket` forces `SO_BINDTODEVICE("lo")` and `accept_socket` rejects non-loopback peers (`127.0.0.0/8` / `::1`) for security.
  - **On Android:** Works **out of the box with zero patches**, because `adb forward tcp:<port> tcp:<port>` connects directly to Android's loopback (`127.0.0.1`).
  - **On Docker:** External `docker run -p` traffic arrives via `eth0` and will be rejected; requires a tiny loopback TCP forwarder inside the container (same pattern as `docker/entrypoint.sh:61-67` for `web-panel.py` on `:27042`).
- **IPA Installation Without Modifying Official `iDroid` APK:**
  - `app/AndroidManifest.xml:70-101` & `app/src/dev/idroid/panel/InstallActivity.java:65-102`: `dev.idroid.panel/.InstallActivity` is `android:exported="true"` and accepts `ACTION_VIEW` (`content://` URI, `application/octet-stream`).
  - `guest/installer/idroid-installd.m:3-19`: unpacks `Payload/*.app` from `/private/var/mobile/Media/iDroidInbox/`, **automatically ad-hoc signs unsigned arm64 Mach-O binaries (`adhoc_sign.h`)**, registers them in `LaunchServices`, and even exposes `openApplicationWithBundleID:`.
  - Docker note (`Dockerfile:16-19`): `idroid-installd` is not built inside the Docker image (needs Xcode/macOS to compile), but `entrypoint.sh:41-46` mounts it automatically from `/opt/idroid/guest/idroid-installd`.
- **Logging:** `kernel/proc.h:83` & `kernel/bsd.cpp:1155` route guest `stdout`/`stderr` (and `os_log` when `OS_ACTIVITY_DT_MODE=1`) into `ikernel` logs.

### B. `arxdeus/xcross` Audit (commit `fd0fecbe0809145ef80888692f9a4224600fb333`, AGPL-3.0-only)
- **Native Windows & Linux — No WSL, No VM, No macOS (`README.md:21-39`).**
- Written in **pure Dart** (`packages/xcross`, `packages/darwin_sdk_kit`, `packages/frontend_server_kit`, `packages/dart_mobile_device`).
- Uses official **Swift 6.4+**, **LLVM (`clang` 20+, `ld64.lld` 19+)**, pure-Dart `Assets.car`/storyboard compilers, and prebuilt Windows/Linux `gen_snapshot` from `arxdeus/xcross_gen_snapshot` matching your exact Flutter engine hash.
- **Darwin SDK (`docs/darwin-sdk.md`):**
  - User downloads `Xcode.xip` once (~3–7 GB via any Windows browser from `xcodereleases.com` with a free Apple ID).
  - `xcross sdk install C:\Downloads\Xcode.xip` decodes `xar -> pbzx -> cpio` in pure Dart (never runs Xcode/macOS), extracts **only** the iOS SDK subset (~1–2 GB) into `%APPDATA%\xcross\swift-sdks\xcross-darwin.artifactbundle`, after which `Xcode.xip` can be deleted.
- **Unsigned IPA Output (`docs/flutter-build.md:15-66`):**
  - `xcross flutter build --target-platform iphone [--debug|--profile|--release] --ipa` writes an **unsigned** `build/xcross-ios/<app>.ipa` by default (fixing Mach-O exec bits even on Windows) — requires **no Apple ID, no provisioning profile, and no physical iPhone** when handed to `iDroid`!
- **Known Limitation (`docs/flutter-plugins.md:8-21`):**
  - Supports **SwiftPM** (`Package.swift`), Dart-only, and FFI plugins.
  - **Does NOT support CocoaPods-only (`.podspec`) plugins** (skips their native iOS code with a warning).
- **Future Deep Integration Hook:** `packages/xcross/lib/src/target/iphone/device/device_backend.dart` (`DeviceBackend`) and `device_run_operation.dart` (`DeviceRunOperation`) cleanly abstract device install/launch/VM-service attachment — could later accept an `IDroidBackend` PR.

---

## 4. Upstream Sync Strategy (Zero Merge Conflicts)

Macless must **never** vendor or hard-fork `xcross` or `iDroid`:

1. **`arxdeus/xcross` → External CLI Adapter (`XcrossAdapter`):**
   - Invoked strictly as an external subprocess.
   - `macless update` delegates to `xcross update`. Zero forked code, clean license boundary with AGPL-3.0.
2. **`tiann/iDroid` → Official APK + Isolated Patch Queue:**
   - Default runtime works against the official unmodified `dev.idroid.panel` APK.
   - Optional `ikernel` tweaks live strictly as minimal unified diffs in `patches/idroid/*.patch`, applied/checked via `scripts/apply-idroid-patches.sh`.
3. **Automated Daily Sync (`.github/workflows/sync-upstream.yml` + `upstream.json`):**
   - Runs daily at `04:00 UTC` (and `workflow_dispatch`).
   - Checks latest `main` commits of both `tiann/iDroid` and `arxdeus/xcross`.
   - Runs `./scripts/apply-idroid-patches.sh --check` against latest `tiann/iDroid`.
   - Opens an automated PR updating `upstream.json` if clean, or opens a GitHub Issue immediately if a patch conflicts or was fixed upstream.

---

## 5. Production Distribution & Legal Boundaries

- **End users NEVER clone `iDroid` or `xcross` or compile source code.**
- **Target 3-step Windows production UX:**
  1. `irm https://raw.githubusercontent.com/<owner>/macless/main/install.ps1 | iex` → installs prebuilt `macless.exe` from GitHub Releases and adds to `PATH`.
  2. `macless setup --xcode C:\Downloads\Xcode.xip` → installs `xcross` (+ `xcross setup` + `xcross sdk install`), installs `adb` & `scrcpy` via `winget`, downloads latest `iDroid.apk` from `tiann/iDroid` GitHub Releases and runs `adb install -r` onto connected Android phone.
  3. `macless doctor` & `macless run --mirror` inside any Flutter project.
- **Strict Legal Rules:**
  - **NEVER** host or redistribute `Xcode.xip`, extracted Apple SDK files, or iOS `.ipsw` firmware. Users provide their own `Xcode.xip` once; `iDroid` downloads `.ipsw` directly on the device.
  - Respect `tiann/iDroid`'s `TRADEMARKS.md` (if ever shipping a custom patched APK, use a distinct package ID and signing key, and comply with GPL-3.0).
  - Avoid Apple trademarks (`iOS`, `iPhone`) in project branding (hence **`Macless`**).
- **Outreach Plan for `tiann` (iDroid creator):**
  - Do NOT send a cold concept pitch. First produce **Proof of Work**: a working 30-second video of Flutter Hot Reload on `iDroid` + (if needed) a clean minimal PR for `ikernel`. Keep outreach 100% technical and open-source.

---

## 6. Current Repository State (Built & Verified on 2026-12-13)

```text
macless/
├── AGENT.md                                            # This handoff & context file
├── README.md                                           # Project overview & quick start
├── upstream.json                                       # Verified upstream pins (xcross + iDroid)
├── .gitignore
├── .github/workflows/
│   └── sync-upstream.yml                               # Daily upstream check + patch verification
├── docs/
│   └── architecture.md                                 # Architecture & upstream-sync spec
├── patches/idroid/
│   ├── 0001-ikernel-shared-anon-exec-for-dart-jit.patch
│   └── 0002-ikernel-csops-debugged-flag.patch
├── scripts/
│   └── apply-idroid-patches.sh                         # --check / --apply / --revert helper
└── cli/
    ├── pubspec.yaml                                    # Pure Dart 3, zero runtime deps
    ├── bin/macless.dart                                # CLI entrypoint
    ├── lib/
    │   ├── macless.dart                                # Barrel export
    │   └── src/
    │       ├── core/
    │       │   ├── console.dart                        # ANSI terminal output
    │       │   ├── process_runner.dart                 # Cross-platform Process runner
    │       │   └── upstream_manifest.dart              # Reads upstream.json
    │       ├── adapters/
    │       │   ├── xcross_adapter.dart                 # External xcross CLI wrapper
    │       │   ├── idroid_android_adapter.dart         # adb + MediaStore Intent + scrcpy + logcat VM URI sniffer + adb forward
    │       │   └── flutter_attach_adapter.dart         # `flutter attach --debug-uri`
    │       └── commands/
    │           ├── command.dart                        # MaclessContext, ParsedArgs, IterableFirstOrNull
    │           ├── doctor_command.dart                 # `macless doctor`
    │           ├── devices_command.dart                # `macless devices`
    │           ├── build_command.dart                  # `macless build`
    │           ├── run_command.dart                    # `macless run`
    │           ├── logs_command.dart                   # `macless logs`
    │           ├── mirror_command.dart                 # `macless mirror`
    │           └── update_command.dart                 # `macless update`
    └── test/
        └── macless_test.dart                           # Self-contained unit tests
```

### Verification Results (Passing as of 2026-12-13)
- `dart analyze` → **No issues found!**
- `dart run test/macless_test.dart` → **All Macless tests passed!**
- `dart compile exe bin/macless.dart -o macless` → **Compiled cleanly**; `./macless doctor` ran and detected Flutter `3.44.2` and `upstream.json`.
- `./scripts/apply-idroid-patches.sh --check ../iDroid` → **Both patches apply cleanly!**

---

## 7. Immediate Resume Checklist on Windows

When continuing on Windows, follow this exact order:

### Step 1: Compile & Verify `macless.exe` on Windows
```powershell
cd path\to\macless\cli
dart pub get
dart analyze
dart run test/macless_test.dart
dart compile exe bin/macless.dart -o macless.exe
.\macless.exe doctor
```

### Step 2: Set Up `xcross` on Windows (One-Time)
```powershell
irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
xcross setup
xcross sdk install C:\Downloads\Xcode.xip
```
Test unsigned build on a fresh Flutter counter app:
```powershell
flutter create macless_demo
cd macless_demo
..\macless\cli\macless.exe build --debug
..\macless\cli\macless.exe build --release
```
Verify `build\xcross-ios\macless_demo.ipa` is produced natively on Windows.

### Step 3: Empirical End-to-End Runtime Proof (CRITICAL!)
Connect an ARM64 Android phone (8GB+ RAM, 50GB+ free, Linux 5.13+ or 5.10 GKI) with official `iDroid` v0.6+ installed:
1. Run `macless run --debug --mirror` inside `macless_demo`.
2. Verify:
   - Does `adb push` + MediaStore `content://` → `dev.idroid.panel/.InstallActivity` install cleanly?
   - Does `macless_demo` (Release AOT) launch on `iDroid`?
   - Does `macless_demo` (**Debug**) launch on `iDroid` without crashing, and print `The Dart VM service is listening on http://127.0.0.1:<port>/...` in `adb logcat`?
   - Does `adb forward` + `flutter attach` achieve live **Hot Reload (`r`)**?
3. **Decision gate:**
   - If Debug crashes on JIT / `vm_remap` / `csops`, apply `patches/idroid/0001` and `0002` to `iDroid`, test again, and prepare an upstream PR to `tiann/iDroid`.
   - If `logcat` does not expose `ikernel` guest `stdout`, check `iDroid`'s log file path / `LogProvider` or add a small log-forwarding hook.

### Step 4: Next Engineering Milestones to Implement
1. **Pluggable `IDroidRuntime` abstraction:**
   - Extract an `IDroidRuntime` interface from `IDroidAndroidAdapter`.
   - Implement `IDroidDockerAdapter` (`--runtime docker`) for Windows ARM64 (Snapdragon + WSL2) and remote ARM64 Linux Docker hosts (`ghcr.io/tiann/idroid:latest` + loopback VM service proxy + `web-panel` / `panel.py`).
2. **Production Installer & Release Pipeline:**
   - Implement `macless setup` command (automates `xcross`, `adb`, `scrcpy`, `iDroid.apk` fetch+install, and `xcross sdk install`).
   - Add `install.ps1` (Windows), `install.sh` (Linux/macOS), and `.github/workflows/release.yml` (builds `macless-windows-x64.exe`, `macless-linux-x64`, `macless-macos-arm64` + SHA-256 checksums on `v*` tags).
3. **CocoaPods Fallback (`--hybrid-ci`):**
   - Detect CocoaPods-only plugins in `.flutter-plugins-dependencies` and optionally generate/trigger a GitHub Actions macOS workflow that builds the initial Debug `Runner.app` once, then uses local `flutter attach` for Hot Reload.
4. **Phase 3 R&D (Direct x86-64 Local iPhone Window):**
   - Prototype a lightweight `qemu-system-aarch64` Linux 6.x VM hosting `ikernel` on x86-64 Windows and benchmark boot time and UI FPS for Flutter development.
