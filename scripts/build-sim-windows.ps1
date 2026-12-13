$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$src = Join-Path $repoRoot 'sim\windows\macless_sim.cpp'
$outExe = Join-Path $repoRoot 'cli\macless-sim.exe'

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vsRoot = $null
if (Test-Path $vswhere) {
  $vsRoot = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1).Trim()
}
if (-not $vsRoot) {
  throw 'Visual Studio Build Tools with C++ x64 workload not found.'
}
$vcvars = Join-Path $vsRoot 'VC\Auxiliary\Build\vcvars64.bat'
if (-not (Test-Path $vcvars)) {
  throw "vcvars64.bat not found at $vcvars"
}

$tmpObjDir = Join-Path ([IO.Path]::GetTempPath()) ("macless-sim-build-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $tmpObjDir | Out-Null

try {
  Write-Host "==> Compiling native Win32 Direct2D macless-sim.exe..."
  $cmd = "`"$vcvars`" >nul && cl.exe /nologo /utf-8 /std:c++17 /O2 /EHsc /W3 /Fo:`"$tmpObjDir\\`" /Fe:`"$outExe`" `"$src`" /link /SUBSYSTEM:WINDOWS"
  & cmd.exe /c $cmd
  if ($LASTEXITCODE -ne 0) { throw "cl.exe failed with exit code $LASTEXITCODE" }
  $sizeKb = [Math]::Round((Get-Item $outExe).Length / 1024.0, 1)
  Write-Host "==> Built $outExe ($sizeKb KB)"
} finally {
  Remove-Item -Path $tmpObjDir -Recurse -Force -ErrorAction SilentlyContinue
}
