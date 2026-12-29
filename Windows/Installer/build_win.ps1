param(
    [ValidateSet("x64", "ARM64")]
    [string]$Arch = "x64",
    [string]$Configuration = "Release",
    [string]$RimeDllDir = ""
)

$ErrorActionPreference = "Stop"
$WinRoot = Split-Path -Parent $PSScriptRoot
$BuildDir = Join-Path $WinRoot "build\$Arch"
$StageDir = Join-Path $WinRoot "stage"

Write-Host "==> Configuring CMake ($Arch / $Configuration)..." -ForegroundColor Cyan
cmake -S $WinRoot -B $BuildDir -G "Visual Studio 17 2022" -A $Arch

Write-Host "==> Building targets..." -ForegroundColor Cyan
cmake --build $BuildDir --config $Configuration --parallel

Write-Host "==> Running C++20 Core unit tests..." -ForegroundColor Cyan
ctest --test-dir $BuildDir -C $Configuration --output-on-failure

Write-Host "==> Staging binaries into $StageDir..." -ForegroundColor Cyan
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
Copy-Item -Force (Join-Path $BuildDir "$Configuration\ShuiShuiTSF.dll") $StageDir
Copy-Item -Force (Join-Path $BuildDir "$Configuration\ShuiShuiServer.exe") $StageDir

if ($RimeDllDir -and (Test-Path $RimeDllDir)) {
    Copy-Item -Force (Join-Path $RimeDllDir "*.dll") $StageDir
} else {
    Write-Warning "未指定 -RimeDllDir，请将 librime 1.18.0+ (含 octagram) 的 rime.dll 放入 $StageDir 后再打包安装。"
}

$Iscc = Get-Command iscc -ErrorAction SilentlyContinue
if ($Iscc) {
    Write-Host "==> Building Inno Setup installer..." -ForegroundColor Cyan
    & $Iscc.Source (Join-Path $PSScriptRoot "ShuiShui.iss")
} else {
    Write-Warning "未检测到 Inno Setup (iscc)，已跳过安装包打包；产物已就绪于 $StageDir。"
}
