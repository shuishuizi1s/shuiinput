# Windows + RTX 5060 Ti 16GB (CUDA 12.8) V2 Pruned Warm-Start Distillation Runner
param(
    [string]$Teacher = "Qwen/Qwen2.5-3B-Instruct",
    [string]$InitBase = "Qwen/Qwen2.5-0.5B-Instruct",
    [switch]$Teacher4Bit = $false,
    [int]$MaxSamples = 3000000,
    [int]$MaxSteps = 6000,
    [switch]$RunStage2DPO = $true,
    [int]$MaxDpoPairs = 120000,
    [switch]$ForceRebuildData = $false,
    [switch]$UseHFMirror
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

New-Item -ItemType Directory -Force -Path (Join-Path $ScriptDir "work") | Out-Null
$LogFile = Join-Path $ScriptDir "work\run_v2.log"

function Invoke-Checked {
    param(
        [string]$Exe,
        [string[]]$CmdArgs
    )
    Write-Host ">>> $Exe $($CmdArgs -join ' ')"
    & $Exe @CmdArgs 2>&1 | Tee-Object -FilePath $LogFile -Append
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code ${LASTEXITCODE}: $Exe $($CmdArgs -join ' ')"
    }
}

"=== V2 Run started at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ===" | Out-File -FilePath $LogFile -Encoding utf8

if ($UseHFMirror) {
    $env:HF_ENDPOINT = "https://hf-mirror.com"
    Write-Host "Using HF mirror: $env:HF_ENDPOINT"
}

if (-not (Test-Path ".venv")) {
    Write-Host "[1/6] Creating Python virtual environment..."
    Invoke-Checked "python" @("-m", "venv", ".venv")
}

$Py = Join-Path $ScriptDir ".venv\Scripts\python.exe"
$Pip = Join-Path $ScriptDir ".venv\Scripts\pip.exe"

Write-Host "[2/6] Checking PyTorch (CUDA 12.8) and dependencies..."
& $Py -c "import torch, transformers, datasets; assert torch.cuda.is_available()" 2>$null
if ($LASTEXITCODE -ne 0) {
    Invoke-Checked $Pip @("install", "--upgrade", "pip")
    Invoke-Checked $Pip @("install", "torch", "--index-url", "https://download.pytorch.org/whl/cu128")
    Invoke-Checked $Pip @("install", "-r", "requirements.txt")
}

Write-Host "[3/6] Verifying CUDA GPU..."
Invoke-Checked $Py @("-c", "import torch; assert torch.cuda.is_available(), 'CUDA unavailable'; print('GPU:', torch.cuda.get_device_name(0), 'VRAM GB:', round(torch.cuda.get_device_properties(0).total_memory/1e9, 1))")

$SubvocabPath = Join-Path $ScriptDir "work\subvocab\subvocab.json"
$TrainDataPath = Join-Path $ScriptDir "work\data_v2\train_teacher_ids.npy"

if ($ForceRebuildData -or -not (Test-Path $SubvocabPath)) {
    Write-Host "[4/6] Building 12,288-token Chinese sub-vocabulary..."
    Invoke-Checked $Py @("build_subvocab.py", "--teacher", $Teacher)
} else {
    Write-Host "[4/6] Reusing existing sub-vocabulary: $SubvocabPath"
}

if ($ForceRebuildData -or -not (Test-Path $TrainDataPath)) {
    Write-Host "[4/6] Preparing V2 large Chinese conversational corpus (target 50M+ tokens)..."
    Invoke-Checked $Py @("prepare_corpus.py", "--teacher", $Teacher, "--out-dir", "work/data_v2", "--max-samples", "$MaxSamples")
} else {
    Write-Host "[4/6] Reusing existing V2 corpus: $TrainDataPath"
}

$CkptRoot = "work/checkpoints/shuishui-t9-v2-46m"
Write-Host "[5/6] Stage 1 (V2): Pruned 0.5B warm-start + $Teacher KL distillation (max_steps=$MaxSteps)..."
$DistillArgs = @(
    "train_distill.py",
    "--teacher", $Teacher,
    "--init-from-pruned", $InitBase,
    "--data-dir", "work/data_v2",
    "--out-dir", $CkptRoot,
    "--epochs", "2",
    "--max-steps", "$MaxSteps"
)
if ($Teacher4Bit) {
    $DistillArgs += "--teacher-4bit"
}
Invoke-Checked $Py $DistillArgs

$Stage1Best = "$CkptRoot/best"
if (-not (Test-Path (Join-Path $ScriptDir "work\checkpoints\shuishui-t9-v2-46m\best\model.safetensors"))) {
    throw "Stage 1 did not produce best/model.safetensors! Check $LogFile"
}

# Always export Stage-1 best separately so we can benchmark Stage-1 vs Stage-2 cleanly
Invoke-Checked $Py @("export_model.py", "--ckpt", $Stage1Best, "--out-dir", "work/exported/shuishui-t9-v2-s1-hf")

$ExportCkpt = $Stage1Best
if ($RunStage2DPO) {
    Write-Host "[6/6] Stage 2 (V2): Gentle T9 collision DPO fine-tuning (lr=3e-5, beta=0.2)..."
    Invoke-Checked $Py @("train_t9_dpo.py", "--ckpt", $Stage1Best, "--data-dir", "work/data_v2", "--out-dir", "$CkptRoot/dpo_best", "--max-pairs", "$MaxDpoPairs")
    $ExportCkpt = "$CkptRoot/dpo_best"
}

Invoke-Checked $Py @("export_model.py", "--ckpt", $ExportCkpt, "--out-dir", "work/exported/shuishui-t9-v2-dpo-hf")

$FinalWeights = Join-Path $ScriptDir "work\exported\shuishui-t9-v2-dpo-hf\model.safetensors"
if (-not (Test-Path $FinalWeights)) {
    throw "Export failed: missing $FinalWeights! Check $LogFile"
}
$SizeMB = [math]::Round((Get-Item $FinalWeights).Length / 1MB, 1)
Write-Host "All done! V2 exported weights: $FinalWeights (${SizeMB} MB)"
