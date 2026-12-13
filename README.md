<div align="center">

# Macless

**Build, install, display, and hot-reload Flutter iOS apps on Windows & Linux — with no Mac, no iPhone, no Apple ID, no Android root, and no patched runtime.**

[![CI](https://github.com/saeedahmed725/macless/actions/workflows/ci.yml/badge.svg)](https://github.com/saeedahmed725/macless/actions/workflows/ci.yml)
[![Latest Release](https://img.shields.io/github/v/release/saeedahmed725/macless?style=flat-square&label=Release)](https://github.com/saeedahmed725/macless/releases/latest)
[![Dart 3](https://img.shields.io/badge/Dart-3.5%2B-0175C2?style=flat-square&logo=dart&logoColor=white)](https://dart.dev)
[![Flutter iOS](https://img.shields.io/badge/Flutter-iOS%2026%2F27-02569B?style=flat-square&logo=flutter&logoColor=white)](https://flutter.dev)
[![Platform](https://img.shields.io/badge/Host-Windows%20%7C%20Linux-24292E?style=flat-square)](#installation-step-by-step)
[![Zero Dependencies](https://img.shields.io/badge/CLI-Zero%20Runtime%20Deps-2ea043?style=flat-square)](cli/)

</div>

---

**Macless** turns an ordinary Windows or Linux PC + an ARM64 Android phone into a complete Flutter iOS development workstation with **sub-300ms live Hot Reload (`r`)**, **Flutter DevTools**, and a **native Xcode-Simulator-style desktop window (`macless panel`)**.

It orchestrates two open-source projects cleanly without vendoring or maintaining hard forks:

1. **[arxdeus/xcross](https://github.com/arxdeus/xcross)** — compiles Flutter iOS apps (Debug JIT, Profile, and Release AOT `.ipa`) natively on Windows/Linux using official Swift + LLVM (`clang` / `ld64.lld`).
2. **[tiann/iDroid](https://github.com/tiann/iDroid)** — runs real ARM64 iOS natively on an ARM64 Android phone (no root required) and automatically ad-hoc signs unsigned `.ipa` bundles via `idroid-installd`.

### What Makes Macless Different
- **Zero-Patch Live Hot Reload (`<300ms`):** Automatically injects a tiny Debug-only `dyld` interposer (`libMaclessDebugShim.dylib`) into `--debug` `.ipa` builds so Flutter's ARM64 Dart JIT and `flutter attach` run on **stock unmodified `iDroid v0.6+`** with zero changes to your Flutter code or Android phone. (`--release` and `--profile` builds stay 100% untouched.)
- **Native Windows iOS Simulator Window (`macless panel`):** Streams iOS directly from `ikernel` port `27042` (zero Android UI!) through an on-device Turbo JPEG relay (`MaclessRelay`) into a lightweight 200 KB Win32 + Direct2D desktop window with `<2 ms` touch/keyboard input, clickable titanium side buttons, and PNG screenshots.
- **No Apple ID Required for Local Dev:** `xcross` builds unsigned ARM64 `.ipa` bundles and `iDroid` ad-hoc signs them locally on install.

---

## How It Works

```text
Windows / Linux PC (Flutter + VS Code + Macless CLI)
  │
  ├── macless run (Debug + Hot Reload):
  │     1. xcross flutter build --debug   ──► unsigned arm64 <app>.app (native, no Mac)
  │     2. DebugShimInjector (pure Dart)  ──► injects LC_LOAD_DYLIB libMaclessDebugShim.dylib
  │                                           + packs POSIX-0755 <app>.ipa (Debug only)
  │     3. adb push + MediaStore scan     ──► dev.idroid.panel/.InstallActivity (Android 10–17)
  │     4. idroid-installd                ──► ad-hoc signs & registers app on iOS
  │     5. adb forward tcp:8888           ──► polls http://127.0.0.1:8888/getVM
  │     6. flutter attach                 ──► live Hot Reload (r), Hot Restart (R), DevTools!
  │
  └── macless panel (Native iOS Simulator Window):
        ├── On-device MaclessRelay DEX (port 27045) ──► fast strided JPEG over USB
        ├── Dedicated IDNP=1 input socket (port 27042) ──► <2 ms touch / scroll / HID keys
        └── Native Win32/Direct2D window (`macless-sim.exe`, or `--web` on Linux/macOS)
```

---

## Requirements

### 1. Host PC (Windows 10/11 x64 or Linux x86_64/ARM64)
| Requirement | Notes |
| --- | --- |
| **Flutter SDK** (`Dart 3.5+`) | [flutter.dev](https://flutter.dev) (ensure `flutter` and `dart` are on `PATH`) |
| **Android Platform Tools (`adb`)** | From Android Studio or standalone [platform-tools](https://developer.android.com/tools/releases/platform-tools) |
| **`xcross` + Swift 6.4+ + LLVM 20+** | Installed in Step 1 below |
| **Apple Xcode 26 or 27 SDK** | Extracted once from an official `Xcode.xip` (never redistributed) |
| **Visual Studio C++ Build Tools** *(Windows, source builds only)* | **Not required** when using the one-line installer or prebuilt [GitHub Releases](https://github.com/saeedahmed725/macless/releases/latest) (already includes `macless-sim.exe`) |

### 2. Android Phone Hosting `iDroid`
- **CPU:** ARM64 (`arm64-v8a`) with LSE atomics
- **Kernel:** Linux `5.13+` (or Android `5.10+` GKI)
- **RAM / Storage:** `8 GB+` RAM recommended, `~50 GB` free storage for iOS firmware
- **Root:** **NOT required**
- **Setup:** Enable **USB Debugging** in Android Developer Options and install the official [tiann/iDroid](https://github.com/tiann/iDroid/releases) APK (`v0.6+`).

---

## Installation (Step-by-Step)

### Step 1 — Set up `xcross`, Swift, and LLVM on your PC

#### Windows (PowerShell)
```powershell
# 1. Install xcross CLI
irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex

# 2. Install Swift 6.4+ and LLVM 20+ (clang + ld64.lld)
#    You can run `xcross setup`, or install directly with winget:
winget install --id Swift.Toolchain -e
winget install --id LLVM.LLVM -e
```
> **Important on Windows:** Make sure `C:\Program Files\LLVM\bin` is in your User `PATH` (open a new PowerShell window after installing) so `xcross` uses stock LLVM `ld64.lld` instead of Swift's assertion-enabled linker.

#### Linux
```bash
# 1. Install Swift 6.4+ (recommended via swiftly: https://www.swift.org/install/linux/)
# 2. Install xcross + LLVM toolchain
curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/install.sh | sh
xcross setup
```

---

### Step 2 — Install the Darwin iOS SDK in `xcross` (Once)

`xcross` needs iOS headers and `.tbd` stubs from Xcode **26** or **27** (both produce apps fully compatible with iOS 27 on `iDroid`).

> **Windows Prerequisite:** Enable **Developer Mode** (`Settings → System → For developers`) or run PowerShell as Administrator so Windows can create the symlinks inside the Darwin SDK.

Download an official full `Xcode.xip` (Xcode 26.x or 27.x — not Command Line Tools) from [Apple Developer](https://developer.apple.com/download/all/) or [xcodereleases.com](https://xcodereleases.com/), then extract it once into `xcross`:
```powershell
xcross sdk install C:\Downloads\Xcode_26.x.xip
```
Once finished, you can delete the `Xcode.xip` file to reclaim disk space.

Verify your iOS toolchain:
```powershell
xcross flutter doctor
```
All lines under **`[✓] iOS toolchain`** (`swift`, `clang++`, `llvm-ar`, `iOS clang`, `iOS linker`, `Darwin SDK`) must be green.
> **Note:** You can safely ignore `✗ Device tools (pymobiledevice3)` — `pymobiledevice3` is only for physical iPhones and is **not used** by Macless + iDroid.

---

### Step 3 — Set up `iDroid` on your Android Phone

1. Install the official **`iDroid`** APK (`v0.6+`) from [tiann/iDroid/releases](https://github.com/tiann/iDroid/releases).
2. Open `iDroid` and complete its guided setup (it downloads the official Apple IPSW components and boots iOS on your phone).
3. On Android 12+, disable child process restrictions in **Developer Options → Disable child process restrictions** (or follow `iDroid`'s built-in ADB prompt).
4. Connect your phone to your PC via USB and accept the **Allow USB Debugging** prompt.

---

### Step 4 — Install Macless

#### Option 1 — One-Line Installer (Recommended, Prebuilt Binaries)

**Windows (PowerShell):**
```powershell
irm https://raw.githubusercontent.com/saeedahmed725/macless/main/install.ps1 | iex
```
Downloads the latest prebuilt **`macless.exe` + `macless-sim.exe`** from [GitHub Releases](https://github.com/saeedahmed725/macless/releases/latest) into `%LOCALAPPDATA%\macless\bin` and adds it to your User `PATH` — **no Visual Studio Build Tools or `git` required** (and automatically falls back to building from source if needed).

**Linux / macOS:**
```bash
curl -fsSL https://raw.githubusercontent.com/saeedahmed725/macless/main/install.sh | sh
```
Downloads the latest prebuilt `macless` binary (`linux-x64`, `linux-arm64`, or `macos-arm64`) into `~/.local/bin`.

#### Option 2 — Direct Download from GitHub Releases
Grab the prebuilt archive directly from **[Releases](https://github.com/saeedahmed725/macless/releases/latest)** (`macless-windows-x64.zip`, `macless-linux-x64.tar.gz`, `macless-linux-arm64.tar.gz`, or `macless-macos-arm64.tar.gz`) and extract it to a folder on your `PATH`.

#### Option 3 — Build Manually from Source
```powershell
git clone https://github.com/saeedahmed725/macless.git
cd macless

# Compile macless CLI (zero external Dart packages!)
cd cli
dart pub get --offline
dart compile exe bin/macless.dart -o macless.exe   # Windows
# dart compile exe bin/macless.dart -o macless     # Linux / macOS

# (Windows optional) Build native Win32/Direct2D Simulator window -> cli/macless-sim.exe
cd ..
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-sim-windows.ps1
```

---

## Quick Start

### 1. Check Your Setup
```powershell
macless doctor
```

### 2. Open the Native iOS Simulator Window (Optional)
```powershell
macless panel
```
> **Pro Tip for Smooth 30 FPS Display:** When the `iDroid` app is open on your phone's screen, `ikernel` pauses live port `27042` frame streaming during animations and only sends a settled frame after motion stops. Simply **press Android Home (minimize `iDroid` to the background) or lock/turn off your phone screen** — `ikernel` immediately switches to full **live 30 FPS streaming** to your desktop Simulator window while touch latency stays under `2 ms`!

### 3. Build, Install & Hot Reload Your Flutter App!
Inside any Flutter project (or pass `--project <path>`):
```powershell
macless run
```
What happens automatically:
1. Builds your unsigned Debug ARM64 bundle via `xcross`.
2. Compiles/caches `libMaclessDebugShim.dylib`, injects `LC_LOAD_DYLIB` into `Runner`, and packs a POSIX-permissioned `.ipa`.
3. Pushes and hands the `.ipa` to `iDroid`'s `InstallActivity` over USB (compatible with Android 10–17 MediaStore).
4. Forwards port `8888` (`adb forward tcp:8888 tcp:8888`) and waits for the Dart VM Service.
5. Open your app from the iOS Home Screen → **`flutter attach` connects automatically!**
6. Edit any Dart file and press **`r`** for **Hot Reload** or **`R`** for **Hot Restart**!

---

## Command Reference

| Command | Description | Key Options |
| --- | --- | --- |
| `macless doctor` | Verify Flutter, `xcross`, ADB, `scrcpy`, and connected ARM64 `iDroid` devices | — |
| `macless devices` | List connected Android devices eligible to host `iDroid` | — |
| `macless build` | Build an unsigned arm64 iOS `.ipa` locally (no Mac or Apple ID) | `--debug` *(default)*, `--profile`, `--release`, `--project <dir>`, `--flavor <name>`, `-t <main.dart>`, `-D KEY=VAL`, `--vm-port <8888>`, `--no-shim` |
| `macless run` | Build → Install to `iDroid` → Forward VM Service → Attach live Hot Reload | All `build` options + `-d <serial>`, `--no-attach`, `--skip-build --ipa <path>`, `--debug-uri <uri>`, `--mirror` |
| `macless panel` | Open the direct iOS-only simulator window (`macless-sim.exe` on Windows, browser UI via `--web`) | `-d <serial>`, `--web`, `--raw`, `--port <8742>`, `--panel-port <27042>`, `--relay-port <27045>`, `--host <ip>`, `--no-open` |
| `macless logs` | Stream live `iDroid`, `ikernel`, and Flutter logs over ADB | `-d <serial>` |
| `macless mirror` | Mirror the full Android screen via `scrcpy` | `-d <serial>` |
| `macless update` | Update `xcross` and check `iDroid` upstream status | `--check` |

### Examples
```powershell
# Run in Debug mode with automatic Hot Reload on a specific project
macless run --project C:\dev\my_flutter_app

# Build a clean Release AOT .ipa (zero debug shim included)
macless build --release --project C:\dev\my_flutter_app

# Install & test a Release AOT .ipa on iDroid
macless run --release --project C:\dev\my_flutter_app

# Open the Simulator window in browser mode (works on Linux/macOS too)
macless panel --web
```

---

## Native Windows Simulator (`macless panel`)

When `macless-sim.exe` is built next to `macless.exe`, `macless panel` opens a native Win32 + Direct2D + DirectWrite macOS-style iOS Simulator window:

- **Toolbar Controls:** Home, App Switcher, Control Center, Save PNG Screenshot (to Desktop), Stream Quality (`Fast 390p` / `HD 585p` / `Full 1170p`), Always-on-Top Pin.
- **Clickable Titanium Frame Buttons:** Action, Volume Up, Volume Down, Side/Power.
- **Keyboard Shortcuts:**
  - `Ctrl+Shift+H` — Home
  - `Ctrl+L` — Side / Power Button (wake or sleep display)
  - `Ctrl+S` — Save PNG Screenshot to Desktop
  - `Ctrl+Up` / `Ctrl+Down` — Volume Up / Down
  - Right-click anywhere — Full context menu
- **Direct Keyboard & Scroll:** Typing and mouse-wheel scrolling go straight to iOS via `IDTC`/`IDKY` on a dedicated `IDNP=1` low-latency socket.

---

## How Zero-Patch Hot Reload Works

On stock unmodified `iDroid v0.6`, running a raw Flutter Debug `.ipa` hits three friction points: Flutter's iOS 14+ debugger check (`sysctl KERN_PROC_PID` `P_TRACED`), Dart VM's `vm_remap` dual-mapping of private executable pages, and `thread_swap_exception_ports` during Dart's JIT write probe.

Instead of asking users to fork/rebuild `iDroid` or root their phone, **`macless build --debug` / `macless run --debug`** compiles [`shim/MaclessDebugShim.m`](shim/MaclessDebugShim.m) once (cached in `%LOCALAPPDATA%\macless\shim-cache`) and injects `LC_LOAD_DYLIB @rpath/libMaclessDebugShim.dylib` into `Runner` via pure Dart ([`MachOInjector`](cli/lib/src/debug/macho_injector.dart)):

1. Reports `P_TRACED` on `sysctl(KERN_PROC_PID)` so Flutter permits Debug JIT launch.
2. Promotes private executable pages to `MAP_SHARED | MAP_ANON | MAP_JIT` before `vm_remap` so stock `iDroid` shares physical pages across Dart JIT RX/RW views.
3. Stubs `thread_swap_exception_ports` / `thread_set_exception_ports` fallback to `KERN_SUCCESS` when `ikernel` returns `MIG_BAD_ID`.
4. Swizzles `-[NSProcessInfo arguments]` on iOS 26/27's `_NSSwiftProcessInfo` to pass `--vm-service-port=8888 --disable-service-auth-codes`, enabling deterministic `adb forward` + `flutter attach` without scraping `logcat`.

> **Release Safety:** `libMaclessDebugShim.dylib` is **never** injected into `--profile` or `--release` builds (and can be opted out of Debug builds with `--no-shim`).

---

## Troubleshooting & FAQ

<details>
<summary><b>1. <code>xcross flutter doctor</code> shows <code>✗ Device tools (pymobiledevice3)</code></b></summary>

You can ignore this completely when using Macless + `iDroid`. `pymobiledevice3` is only needed for connecting a physical iPhone over USB. As long as `[✓] iOS toolchain` is completely green, Macless will build and Hot Reload cleanly.
</details>

<details>
<summary><b>2. Touch is instant on my phone, but the <code>macless panel</code> window updates slowly while scrolling</b></summary>

Minimize the `iDroid` app on your Android phone (press Android Home) or turn off your phone screen. While `iDroid` is visible on the Android screen, `ikernel` sends frames directly to Android's SurfaceFlinger and suppresses port `27042` updates until 100ms after animations stop. Backgrounding `iDroid` unlocks live 30 FPS streaming to your PC.
</details>

<details>
<summary><b>3. What about Flutter plugins (SwiftPM vs CocoaPods)?</b></summary>

`xcross` natively supports Dart-only, FFI/native-asset, and Swift Package Manager (`Package.swift`) plugins — and `MachOInjector` preserves all of them automatically. Legacy CocoaPods-only plugins without SwiftPM support are skipped by `xcross`.
</details>

<details>
<summary><b>4. Does Macless modify or uninstall <code>iDroid</code> on my phone?</b></summary>

Never. Macless works strictly with the official unmodified `dev.idroid.panel` APK over standard `adb` commands.
</details>

---

## Upstream Synchronization & Architecture

Macless stays permanently synced with both upstreams without hard forks:
- **`arxdeus/xcross`** is invoked as an external CLI adapter (`macless update` delegates to `xcross update`).
- **`tiann/iDroid`** works unmodified via its public `InstallActivity` and port `27042` panel link; optional reference kernel diffs live in [`patches/idroid/`](patches/idroid/) and are verified daily by [`.github/workflows/sync-upstream.yml`](.github/workflows/sync-upstream.yml).

See [`docs/architecture.md`](docs/architecture.md) for deep technical details.

## Legal & Credits

- Built on top of **[arxdeus/xcross](https://github.com/arxdeus/xcross)** and **[tiann/iDroid](https://github.com/tiann/iDroid)** — huge credit to both teams!
- **Apple IP Notice:** Macless does **not** host, bundle, or redistribute Xcode, Apple Darwin SDKs, or iOS `.ipsw` firmware files. Users supply their own official Xcode SDK and Apple firmware directly.
