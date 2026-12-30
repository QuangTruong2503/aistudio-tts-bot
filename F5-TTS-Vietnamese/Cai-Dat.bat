@echo off
setlocal
cd /d "%~dp0"
if /i "%~1"=="cpu" goto cpu
if /i "%~1"=="cuda" goto cuda
if /i "%~1"=="f5" goto f5

echo   F5-TTS Vietnamese va VieNeu-TTS v3 Turbo
echo.
echo   1. VieNeu - CPU (ONNX)
echo   2. VieNeu - GPU NVIDIA (CUDA 12.8)
echo   3. F5-TTS ViVoice - tu dong chon GPU hoac CPU
echo   4. Thoat
echo.
choice /c 1234 /n /m "Chon 1, 2, 3 hoac 4: "
if errorlevel 4 exit /b 0
if errorlevel 3 goto f5
if errorlevel 2 goto cuda
if not errorlevel 1 exit /b 1

:cpu
if exist "%~dp0vieneu-cpu\python.exe" (
    echo VieNeu CPU da co san. Mo Mo-F5-TTS.bat de dung offline.
    set "result=0"
    goto finish
)
set "setup=setup-vieneu.ps1"
set "options="
goto install

:cuda
set "setup=setup-vieneu.ps1"
set "options=-Cuda"
goto install

:f5
set "setup=setup.ps1"
set "options="
where git.exe >nul 2>&1 || goto missing

:install
for %%P in (uv.exe ffmpeg.exe ffprobe.exe) do (
    where %%P >nul 2>&1 || goto missing
)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0%setup%" %options%
set "result=%errorlevel%"
if not "%result%"=="0" echo Cai dat chua thanh cong. Xem loi o tren va huong dan trong SETUP_AGENT.md.
goto finish

:missing
echo Thieu cong cu. Chay cac lenh tuong ung trong PowerShell, sau do mo lai Cai-Dat.bat.
where uv.exe >nul 2>&1 || echo winget install --id astral-sh.uv -e
where ffmpeg.exe >nul 2>&1 || echo winget install --id Gyan.FFmpeg -e
where ffprobe.exe >nul 2>&1 || echo Neu thieu ffprobe, hay cai FFmpeg ban day du.
if "%setup%"=="setup.ps1" (
    where git.exe >nul 2>&1 || echo winget install --id Git.Git -e
)
set "result=1"

:finish
if "%~1"=="" pause
exit /b %result%
