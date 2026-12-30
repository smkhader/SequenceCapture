@echo off
setlocal
cd /d "%~dp0"

set "NAME=SequenceCapture"
set "VERSION=%~1"
if "%VERSION%"=="" set "VERSION=7.10"
set "NOPAUSE=%~2"

if not exist "%NAME%.ps1" ( echo ERROR: %NAME%.ps1 not found in %CD% & goto :fail )
if not exist "%NAME%.ico" ( echo ERROR: %NAME%.ico not found in %CD% & goto :fail )
if exist "%NAME%.exe" del /q "%NAME%.exe"

echo Building %NAME%.exe v%VERSION% ...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$ErrorActionPreference='Stop';" ^
  "try {" ^
  "  if (-not (Get-Module -ListAvailable ps2exe)) {" ^
  "    Write-Host 'Installing ps2exe (first run only)...';" ^
  "    [Net.ServicePointManager]::SecurityProtocol = 'Tls12';" ^
  "    Install-PackageProvider NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null;" ^
  "    Install-Module ps2exe -Scope CurrentUser -Force -AllowClobber" ^
  "  };" ^
  "  Import-Module ps2exe -Force;" ^
  "  Invoke-ps2exe -inputFile '%NAME%.ps1' -outputFile '%NAME%.exe' -iconFile '%NAME%.ico' -noConsole -STA -title 'Sequence Capture' -product 'Sequence Capture' -company 'M. Khader' -version '%VERSION%.0.0'" ^
  "} catch { Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red; exit 1 }"
if errorlevel 1 goto :fail
if not exist "%NAME%.exe" ( echo ERROR: %NAME%.exe was not created & goto :fail )

echo.
echo Done: %CD%\%NAME%.exe  (v%VERSION%)
if /i not "%NOPAUSE%"=="nopause" pause
exit /b 0

:fail
echo BUILD FAILED
if /i not "%NOPAUSE%"=="nopause" pause
exit /b 1


