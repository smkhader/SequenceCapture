@echo off
setlocal
cd /d "%~dp0"

set "NAME=Sequence-Capture"
set "VERSION=7.10.0.0"

if not exist "%NAME%.ps1" (
    echo ERROR: %NAME%.ps1 not found in %CD%
    pause & exit /b 1
)
if not exist "%NAME%.ico" (
    echo ERROR: %NAME%.ico not found in %CD%
    pause & exit /b 1
)

echo Building %NAME%.exe ...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "if (-not (Get-Module -ListAvailable ps2exe)) { Install-Module ps2exe -Scope CurrentUser -Force }; " ^
  "Invoke-ps2exe -inputFile '%NAME%.ps1' -outputFile '%NAME%.exe' -iconFile '%NAME%.ico' " ^
  "-noConsole -STA -title 'Sequence Capture' -product 'Sequence Capture' " ^
  "-company 'M. Khader' -version '%VERSION%'"

if errorlevel 1 (
    echo BUILD FAILED
    pause & exit /b 1
)
echo Done: %CD%\%NAME%.exe
pause
