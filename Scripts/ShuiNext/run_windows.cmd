@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0" || exit /b 1
set "PY=.venv\Scripts\python.exe"
set "PYTHONUTF8=1"
set "PIP_DISABLE_PIP_VERSION_CHECK=1"
set "PIP_TIMEOUT=120"
set "PIP_RETRIES=6"
if exist "%PY%" goto :deps
echo Preparing a local Python 3.11 environment...
py -3.11 -c "import struct;assert struct.calcsize('P')==8" >nul 2>&1
if errorlevel 1 goto :portable
py -3.11 -m venv .venv || goto :fail
goto :deps

:portable
if exist ".tools" goto :tools
mkdir ".tools" || goto :fail
:tools
echo Installing private Python tools for Windows x64...
if exist ".tools\uv.whl" goto :verify
curl.exe --fail --location --retry 4 --connect-timeout 30 --output ".tools\uv.tmp" "https://files.pythonhosted.org/packages/bf/58/06a44d31faa6c149eb8ff52b5f8788a1a7ab49a99600d648c49c96d0f53d/uv-0.14.0-py3-none-win_amd64.whl" || goto :fail
move /Y ".tools\uv.tmp" ".tools\uv.whl" >nul || goto :fail
:verify
powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$ErrorActionPreference='Stop'; $file=(Resolve-Path '.tools\uv.whl').Path; if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ne 'bf2aa77b0798ddc74520593c4a89f37deca603761eec08a792587a934f42ecb3') { Move-Item -LiteralPath $file -Destination '.tools\uv.bad' -Force; throw 'uv checksum mismatch' }; Add-Type -AssemblyName System.IO.Compression.FileSystem; $zip=[IO.Compression.ZipFile]::OpenRead($file); try { $entry=$zip.GetEntry('uv-0.14.0.data/scripts/uv.exe'); [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,(Join-Path (Split-Path $file) 'uv.exe'),$true) } finally { $zip.Dispose() }" || goto :fail
set "UV_PYTHON_INSTALL_DIR=%CD%\.tools\python"
".tools\uv.exe" venv --python 3.11 --seed .venv || goto :fail

:deps
echo Checking PyTorch cu128 and data tools...
"%PY%" -c "import pip" >nul 2>&1
if not errorlevel 1 goto :data
"%PY%" -m ensurepip --upgrade || goto :fail
:data
"%PY%" -c "import numpy,ijson,pyarrow.parquet;assert numpy.__version__=='1.26.4' and pyarrow.__version__=='19.0.1'" >nul 2>&1
if not errorlevel 1 goto :torch
"%PY%" -m pip install --only-binary=:all: numpy==1.26.4 ijson==3.3.0 pyarrow==19.0.1 || goto :fail
:torch
"%PY%" -c "import torch;assert torch.version.cuda=='12.8' and torch.__version__.startswith('2.7.1')" >nul 2>&1
if not errorlevel 1 goto :launch
"%PY%" -m pip install --only-binary=:all: "pip>=25.2" || goto :fail
"%PY%" -m pip install --resume-retries 6 --only-binary=:all: torch==2.7.1+cu128 --index-url https://download.pytorch.org/whl/cu128 || goto :fail
:launch
"%PY%" -u pipeline.py %* || goto :fail
popd
exit /b 0
:fail
echo Training stopped. Check the first error above, then restart.
popd
exit /b 1
