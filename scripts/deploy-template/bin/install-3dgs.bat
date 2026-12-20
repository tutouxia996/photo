@echo off
setlocal EnableExtensions

REM ============================================================
REM  Pure ASCII only (GBK-safe on CN Windows).
REM  Default install roots: E:\tools  E:\ffmpeg  E:\uploadPath\album
REM  Override example:
REM    install-3dgs.bat -ToolsRoot D:\tools -FfmpegRoot D:\ffmpeg -UploadRoot D:\uploadPath\album
REM ============================================================

echo.
echo ===== install-3dgs.bat =====
echo Default target: E:\tools / E:\ffmpeg / E:\uploadPath\album
echo.

cd /d "%~dp0"
if errorlevel 1 (
  echo [ERROR] Cannot enter bin folder
  goto fail
)

where powershell >nul 2>&1
if errorlevel 1 (
  echo [ERROR] PowerShell not found
  goto fail
)

if not exist "%~dp0install-3dgs.ps1" (
  echo [ERROR] Missing install-3dgs.ps1
  goto fail
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-3dgs.ps1" -NoPause %*
set "EXIT_CODE=%ERRORLEVEL%"
echo.
if not "%EXIT_CODE%"=="0" (
  echo [FAILED] Install exit code %EXIT_CODE%
  echo If no E: drive, run with -ToolsRoot D:\tools -FfmpegRoot D:\ffmpeg -UploadRoot D:\uploadPath\album
) else (
  echo [OK] Install finished. Restart start.bat to apply config.
)
goto end

:fail
set "EXIT_CODE=1"
echo.
echo ===== INSTALL FAILED =====

:end
echo.
pause
exit /b %EXIT_CODE%
