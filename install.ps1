# Macless Installer for Windows
# Usage:
#   irm https://raw.githubusercontent.com/saeedahmed725/macless/main/install.ps1 | iex
# Or from a local checkout:
#   .\install.ps1 -Local

param(
    [switch]$Local,
    [string]$InstallDir = "$env:LOCALAPPDATA\macless\bin",
    [string]$RepoUrl = "https://github.com/saeedahmed725/macless.git"
)

$ErrorActionPreference = 'Stop'

function Resolve-DartExe {
    $cmd = Get-Command dart -ErrorAction SilentlyContinue
    if ($cmd) {
        # Prefer dart.exe directly over dart.bat when Flutter SDK is on PATH.
        $flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
        if ($flutterCmd) {
            $flutterRoot = Split-Path -Parent (Split-Path -Parent $flutterCmd.Source)
            $sdkDart = Join-Path $flutterRoot 'bin\cache\dart-sdk\bin\dart.exe'
            if (Test-Path $sdkDart) { return $sdkDart }
        }
        return $cmd.Source
    }
    throw "Dart / Flutter SDK not found on PATH. Install Flutter from https://flutter.dev first."
}

$dartExe = Resolve-DartExe
Write-Host "==> Using Dart: $dartExe" -ForegroundColor Cyan

$tempClone = $null
$repoRoot = $null

if ($Local -or (Test-Path (Join-Path (Get-Location).Path 'cli\bin\macless.dart'))) {
    $repoRoot = (Get-Location).Path
    Write-Host "==> Building from local checkout: $repoRoot" -ForegroundColor Cyan
} else {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw "git is required on PATH. Install Git for Windows (winget install Git.Git) and retry."
    }
    $tempClone = Join-Path $env:TEMP ("macless-install-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    Write-Host "==> Cloning $RepoUrl..." -ForegroundColor Cyan
    & git clone --depth 1 $RepoUrl $tempClone
    if ($LASTEXITCODE -ne 0) { throw "git clone failed." }
    $repoRoot = $tempClone
}

try {
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    $maclessExe = Join-Path $InstallDir 'macless.exe'

    Write-Host "==> Compiling macless.exe (native Windows binary)..." -ForegroundColor Cyan
    Push-Location (Join-Path $repoRoot 'cli')
    try {
        & $dartExe pub get --offline
        if ($LASTEXITCODE -ne 0) {
            & $dartExe pub get
            if ($LASTEXITCODE -ne 0) { throw "dart pub get failed." }
        }
        & $dartExe compile exe bin/macless.dart -o $maclessExe
        if ($LASTEXITCODE -ne 0) { throw "dart compile exe failed." }
    } finally {
        Pop-Location
    }
    Write-Host "  [OK] Installed $maclessExe" -ForegroundColor Green

    # Optionally build native Win32/Direct2D Simulator (macless-sim.exe) if VS C++ Build Tools exist.
    $simBuildScript = Join-Path $repoRoot 'scripts\build-sim-windows.ps1'
    if (Test-Path $simBuildScript) {
        Write-Host "==> Checking Visual Studio Build Tools for native Simulator (macless-sim.exe)..." -ForegroundColor Cyan
        try {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $simBuildScript
            $builtSim = Join-Path $repoRoot 'cli\macless-sim.exe'
            if ($LASTEXITCODE -eq 0 -and (Test-Path $builtSim)) {
                Copy-Item -Force $builtSim (Join-Path $InstallDir 'macless-sim.exe')
                Write-Host "  [OK] Installed $(Join-Path $InstallDir 'macless-sim.exe')" -ForegroundColor Green
            } else {
                Write-Host "  [!] Native simulator build skipped (VS C++ Build Tools not detected). 'macless panel --web' will still work!" -ForegroundColor Yellow
            }
        } catch {
            Write-Host "  [!] Native simulator build skipped: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    # Add $InstallDir to User PATH if not already present.
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @()
    if ($userPath) { $parts = $userPath -split ';' | Where-Object { $_ -ne '' } }
    if ($parts -notcontains $InstallDir) {
        $newPath = (($parts + $InstallDir) -join ';')
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        $env:Path = "$env:Path;$InstallDir"
        Write-Host "  [OK] Added $InstallDir to User PATH" -ForegroundColor Green
    }

    Write-Host ""
    Write-Host "Macless installed successfully!" -ForegroundColor Green
    Write-Host "Open a new terminal and run:" -ForegroundColor White
    Write-Host "  macless doctor" -ForegroundColor Cyan
    Write-Host "  macless panel" -ForegroundColor Cyan
    Write-Host "  macless run" -ForegroundColor Cyan
} finally {
    if ($tempClone -and (Test-Path $tempClone)) {
        Remove-Item -Recurse -Force $tempClone -ErrorAction SilentlyContinue
    }
}
