# Macless Installer for Windows
# Usage (instant prebuilt release — includes macless.exe + macless-sim.exe):
#   irm https://raw.githubusercontent.com/saeedahmed725/macless/main/install.ps1 | iex
# Build from local checkout or source:
#   .\install.ps1 -Local
#   .\install.ps1 -FromSource

param(
    [switch]$Local,
    [switch]$FromSource,
    [string]$Version = "latest",
    [string]$InstallDir = "$env:LOCALAPPDATA\macless\bin",
    [string]$Repo = "saeedahmed725/macless"
)

$ErrorActionPreference = 'Stop'

function Add-ToUserPath([string]$Dir) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @()
    if ($userPath) { $parts = $userPath -split ';' | Where-Object { $_ -ne '' } }
    if ($parts -notcontains $Dir) {
        $newPath = (($parts + $Dir) -join ';')
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        $env:Path = "$env:Path;$Dir"
        Write-Host "  [OK] Added $Dir to User PATH" -ForegroundColor Green
    }
}

function Resolve-DartExe {
    $cmd = Get-Command dart -ErrorAction SilentlyContinue
    if ($cmd) {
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

function Try-InstallPrebuilt([string]$TargetDir, [string]$GitHubRepo, [string]$Tag) {
    $asset = 'macless-windows-x64.zip'
    if ($Tag -eq 'latest') {
        $url = "https://github.com/$GitHubRepo/releases/latest/download/$asset"
    } else {
        $url = "https://github.com/$GitHubRepo/releases/download/$Tag/$asset"
    }

    $tmpDir = Join-Path $env:TEMP ("macless-dl-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $zipPath = Join-Path $tmpDir $asset
    $extractDir = Join-Path $tmpDir 'extracted'

    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Write-Host "==> Downloading prebuilt Macless ($Tag) from GitHub Releases..." -ForegroundColor Cyan
        $prevProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing
        } finally {
            $ProgressPreference = $prevProgress
        }

        Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force
        $downloadedCli = Join-Path $extractDir 'macless.exe'
        if (-not (Test-Path $downloadedCli)) {
            throw "Release archive did not contain macless.exe."
        }

        New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null
        Copy-Item -Force $downloadedCli (Join-Path $TargetDir 'macless.exe')
        Write-Host "  [OK] Installed $(Join-Path $TargetDir 'macless.exe')" -ForegroundColor Green

        $downloadedSim = Join-Path $extractDir 'macless-sim.exe'
        if (Test-Path $downloadedSim) {
            Copy-Item -Force $downloadedSim (Join-Path $TargetDir 'macless-sim.exe')
            Write-Host "  [OK] Installed $(Join-Path $TargetDir 'macless-sim.exe')" -ForegroundColor Green
        }
        return $true
    } catch {
        Write-Host "  [!] Prebuilt download skipped ($($_.Exception.Message)); falling back to building from source..." -ForegroundColor Yellow
        return $false
    } finally {
        if (Test-Path $tmpDir) {
            Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
        }
    }
}

$installed = $false
if (-not $Local -and -not $FromSource) {
    $installed = Try-InstallPrebuilt -TargetDir $InstallDir -GitHubRepo $Repo -Tag $Version
}

if (-not $installed) {
    $dartExe = Resolve-DartExe
    Write-Host "==> Using Dart: $dartExe" -ForegroundColor Cyan

    $tempClone = $null
    $repoRoot = $null

    if ($Local -or (Test-Path (Join-Path (Get-Location).Path 'cli\bin\macless.dart'))) {
        $repoRoot = (Get-Location).Path
        Write-Host "==> Building from local checkout: $repoRoot" -ForegroundColor Cyan
    } else {
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
            throw "git is required to build from source. Install Git for Windows (winget install Git.Git) and retry."
        }
        $repoUrl = "https://github.com/$Repo.git"
        $tempClone = Join-Path $env:TEMP ("macless-install-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
        Write-Host "==> Cloning $repoUrl..." -ForegroundColor Cyan
        & git clone --depth 1 $repoUrl $tempClone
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
    } finally {
        if ($tempClone -and (Test-Path $tempClone)) {
            Remove-Item -Recurse -Force $tempClone -ErrorAction SilentlyContinue
        }
    }
}

Add-ToUserPath -Dir $InstallDir

Write-Host ""
Write-Host "Macless installed successfully!" -ForegroundColor Green
Write-Host "Open a new terminal and run:" -ForegroundColor White
Write-Host "  macless doctor" -ForegroundColor Cyan
Write-Host "  macless panel" -ForegroundColor Cyan
Write-Host "  macless run" -ForegroundColor Cyan
