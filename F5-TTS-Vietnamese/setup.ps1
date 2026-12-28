[CmdletBinding()]
param(
    [ValidateSet('auto', 'cpu', 'cu126', 'cu128')]
    [string]$Backend = 'auto'
)

$ErrorActionPreference = 'Stop'

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program exited with code $LASTEXITCODE. See the output above."
    }
}

function Get-AutomaticBackend {
    if (Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue) {
        $devices = @(& nvidia-smi.exe --query-gpu=driver_version,compute_cap --format=csv,noheader,nounits)
        if ($LASTEXITCODE -eq 0 -and $devices[0] -match '^\s*([\d.]+)\s*,\s*([\d.]+)\s*$') {
            $driver = [version]$Matches[1]
            $capability = [version]$Matches[2]
            if ($capability -ge [version]'10.0') {
                if ($driver -ge [version]'570.65') { return 'cu128' }
            } elseif ($capability -ge [version]'6.0' -and $driver -ge [version]'560.76') {
                return 'cu126'
            }
        }
    }
    return 'cpu'
}

foreach ($program in 'git.exe', 'uv.exe', 'ffmpeg.exe', 'ffprobe.exe') {
    if (-not (Get-Command $program -ErrorAction SilentlyContinue)) {
        throw "$program is missing. Follow the installation steps in SETUP_AGENT.md."
    }
}

$Backend = $Backend.ToLowerInvariant()
if ($Backend -eq 'auto') { $Backend = Get-AutomaticBackend }
Write-Host "PyTorch backend: $Backend"

$source = Join-Path $PSScriptRoot 'F5-TTS-Vietnamese'
$sourceUrl = 'https://github.com/nguyenthienhy/F5-TTS-Vietnamese.git'
$sourceRevision = 'e74db9d5a5e521bb930490e7cd7912438bf7ae84'
if (-not (Test-Path -LiteralPath $source)) {
    Invoke-Checked git.exe @('clone', '--no-tags', $sourceUrl, $source)
    Invoke-Checked git.exe @('-C', $source, 'checkout', '--detach', $sourceRevision)
}
foreach ($file in 'pyproject.toml', 'src\f5_tts\infer\utils_infer.py', 'ref.wav') {
    if (-not (Test-Path -LiteralPath (Join-Path $source $file) -PathType Leaf)) {
        throw "The upstream source folder is incomplete. Missing: $file"
    }
}

$venv = Join-Path $PSScriptRoot '.venv'
$python = Join-Path $venv 'Scripts\python.exe'
if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
    Invoke-Checked uv.exe @('venv', '--python', '3.12', $venv)
}
Invoke-Checked $python @('-c', "import sys; assert sys.version_info[:2] == (3, 12), 'Expected a Python 3.12 virtual environment'")

$torchVersion = "2.8.0+$Backend"
Invoke-Checked uv.exe @('pip', 'install', '--python', $python,
    '--default-index', "https://download.pytorch.org/whl/$Backend",
    "torch==$torchVersion", "torchaudio==$torchVersion")
Invoke-Checked uv.exe @('pip', 'install', '--python', $python, '--editable', $source,
    "torch==$torchVersion", "torchaudio==$torchVersion", 'numpy==1.26.4',
    'datasets==3.6.0', 'pandas==2.2.3', 'pyarrow==20.0.0', 'huggingface-hub[hf-xet]==0.36.2',
    'transformers==4.57.6', 'vocos==0.1.0', 'x-transformers==1.42.11')
if ($Backend -ne 'cpu') {
    Invoke-Checked $python @('-c', "import torch; assert torch.cuda.is_available(), 'CUDA unavailable. Retry with -Backend cpu.'")
}

$hubCli = 'huggingface_hub.cli.hf'
$model = Join-Path $PSScriptRoot 'F5-TTS-Vietnamese-ViVoice'
$modelRevision = '744ca7fe44e7fdc6f5e42c94d61611ff118c0006'
Invoke-Checked $python @('-m', $hubCli, 'download', 'nst1511/F5-TTS-Vietnamese-ViVoice', 'model_last.pt', 'vocab.txt',
    '--revision', $modelRevision, '--local-dir', $model)
$checkpoint = Join-Path $model 'model_last.pt'
$modelSha256 = '5ae8293dd09868d5758cd1edc6b74f53bd0200652d907bd43724a69c7b82ea1f'
if ((Get-FileHash -LiteralPath $checkpoint -Algorithm SHA256).Hash -ne $modelSha256) {
    throw "Unexpected checksum for $checkpoint. Move this file aside and rerun setup."
}
Invoke-Checked $python @('-m', $hubCli, 'download', 'charactr/vocos-mel-24khz', 'config.yaml', 'pytorch_model.bin')

$checkDir = Join-Path $PSScriptRoot 'output\setup-check'
New-Item -ItemType Directory -Path $checkDir -Force | Out-Null
$textFile = Join-Path $checkDir 'sample.txt'
$wavFile = Join-Path $checkDir 'sample.wav'
[IO.File]::WriteAllText($textFile, 'Xin chào, đây là bản kiểm tra giọng đọc tiếng Việt.')
Invoke-Checked $python @((Join-Path $PSScriptRoot 'run_vivoice.py'), $textFile, $wavFile, '--sample-chunks', '1')
Invoke-Checked ffprobe.exe @('-v', 'error', '-select_streams', 'a:0',
    '-show_entries', 'stream=sample_rate,channels,duration', '-of', 'default=noprint_wrappers=1', $wavFile)
Write-Host "Setup complete. Sample: $wavFile"
Write-Host "Open the Windows app with Mo-F5-TTS.bat."
