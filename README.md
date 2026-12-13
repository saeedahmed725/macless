# Macless

**Build, install, and hot-reload Flutter iOS apps from Windows or Linux — without a Mac, Hackintosh, or iPhone.**

Macless connects two open-source projects into a single developer workflow without creating hard-to-maintain forks:

1. **[arxdeus/xcross](https://github.com/arxdeus/xcross)** — compiles Flutter iOS `.ipa` bundles (Debug, Profile, Release) **natively on Windows/Linux** using official Swift + LLVM (`clang` / `ld64.lld`) and `gen_snapshot`.
2. **[tiann/iDroid](https://github.com/tiann/iDroid)** — runs unmodified ARM64 iOS firmware and unsigned `.ipa` apps natively on an ARM64 Android phone (or ARM64 Linux Docker host), automatically ad-hoc signing installed bundles via `idroid-installd`.

## How It Works

```text
Windows / Linux PC (Flutter + VS Code + Macless CLI)
  ├── 1. `xcross flutter build --ipa`  --> unsigned arm64 iOS .ipa (native, no Mac/WSL)
  ├── 2. `adb push` + MediaStore URI   --> dev.idroid.panel/.InstallActivity on Android ARM64
  ├── 3. `idroid-installd`             --> ad-hoc signs & registers app inside iDroid
  ├── 4. `scrcpy` (optional)           --> mirrors iDroid screen to desktop
  └── 5. `adb forward` + `flutter attach` --> live Hot Reload (r) & Hot Restart (R)
```

## Quick Start

### 1. Prerequisites
- **Windows/Linux PC:** Flutter SDK (Dart 3.5+), [`xcross`](https://github.com/arxdeus/xcross) (installed + `xcross setup` + `xcross sdk install Xcode.xip`), Android `adb` (`platform-tools`), and optionally `scrcpy`.
- **iDroid Host:** An ARM64 Android phone (Linux 5.13+ or 5.10 GKI, 8GB+ RAM, 50GB+ free storage) with [`iDroid`](https://github.com/tiann/iDroid) v0.6+ installed, connected via USB.

### 2. Compile `macless` to a Single Native Executable
```bash
cd cli
dart compile exe bin/macless.dart -o macless      # macOS / Linux
dart compile exe bin/macless.dart -o macless.exe  # Windows
```

### 3. Commands
```bash
macless doctor                  # Verify Flutter, xcross, ADB, scrcpy, iDroid phone & pins
macless devices                 # List connected ARM64 Android iDroid hosts
macless build --debug           # Build unsigned debug .ipa locally via xcross
macless build --release         # Build unsigned release AOT .ipa locally via xcross
macless run --mirror            # Build -> Install to iDroid -> Mirror -> Hot Reload!
macless logs                    # Stream live iDroid / ikernel / Flutter logs
macless update                  # Update xcross & check iDroid upstream status
```

## Staying Synced with Upstreams (Zero-Conflict Design)

Macless intentionally avoids vendoring or hard-forking either upstream repository:

- **`arxdeus/xcross`:** Invoked as an external CLI adapter (`XcrossAdapter`). Running `macless update` delegates directly to `xcross update`.
- **`tiann/iDroid`:** Works against the official unmodified `iDroid` APK by default. Optional `ikernel` compatibility tweaks for Flutter Debug JIT live as isolated diffs under [`patches/idroid/`](patches/idroid/) and are verified automatically every day by [`.github/workflows/sync-upstream.yml`](.github/workflows/sync-upstream.yml).

See [`docs/architecture.md`](docs/architecture.md) for full technical details, known limitations (e.g. CocoaPods-only plugins), and the patch-queue design.
