[CmdletBinding()]
param([switch]$Cuda)

$ErrorActionPreference = 'Stop'
foreach ($program in 'uv.exe', 'ffmpeg.exe', 'ffprobe.exe') {
    if (!(Get-Command $program -ErrorAction SilentlyContinue)) {
        throw "Missing $program. See SETUP_AGENT.md."
    }
}
if (!(Get-Command ffplay.exe -ErrorAction SilentlyContinue)) {
    Write-Warning 'Install ffplay for streaming previews.'
}

function Invoke-VieNeuSetup([string]$program, [string[]]$arguments) {
    & $program @arguments
    if ($LASTEXITCODE -ne 0) { throw "$program failed with exit code $LASTEXITCODE." }
}

$venv = Join-Path $PSScriptRoot '.venv-vieneu'
$python = Join-Path $venv 'Scripts\python.exe'
if (![IO.File]::Exists($python)) {
    Invoke-VieNeuSetup uv.exe @('venv', '--python', '3.12', $venv)
}
if ($Cuda) {
    Invoke-VieNeuSetup uv.exe @('pip', 'install', '--python', $python,
        '--default-index', 'https://download.pytorch.org/whl/cu128',
        'torch==2.8.0+cu128', 'torchaudio==2.8.0+cu128')
    Invoke-VieNeuSetup uv.exe @('pip', 'install', '--python', $python, 'transformers==4.57.6')
}
Invoke-VieNeuSetup uv.exe @('pip', 'install', '--python', $python,
    'vieneu==3.8.7', 'gradio==6.16.0', 'huggingface-hub==0.36.2', 'tokenizers==0.22.2')

Push-Location $PSScriptRoot
try {
    $backend = if ($Cuda) { 'cuda' } else { 'cpu' }
    $sample = 'output\setup-check\vieneu.wav'
    [void][IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot 'output\setup-check'))
    Invoke-VieNeuSetup $python @('-X', 'utf8', '-c', "from run_vieneu import load_model, validate_settings; t=load_model(validate_settings(dict(backend='$backend'))); print(t.backend, len(t.list_preset_voices()), 'voices'); t.save(t.infer('Xin chào, đây là giọng đọc tiếng Việt.'), r'$sample'); t.close()")
    Invoke-VieNeuSetup ffprobe.exe @('-v', 'error', '-show_entries', 'stream=sample_rate,channels,duration', $sample)
    Write-Host "VieNeu setup complete. Open Mo-F5-TTS.bat and select VieNeu-TTS v3 Turbo."
} finally {
    Pop-Location
}
