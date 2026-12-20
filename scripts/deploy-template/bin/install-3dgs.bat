@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"

echo.
echo ========================================
echo   本机 3D 高斯一键安装
echo   默认安装到 E: （tools / ffmpeg / uploadPath）
echo ========================================
echo.

where powershell >nul 2>&1
if errorlevel 1 (
  echo [错误] 未找到 PowerShell
  pause
  exit /b 1
)

REM 默认 E:；若要改盘符可：install-3dgs.bat -ToolsRoot D:\tools -FfmpegRoot D:\ffmpeg -UploadRoot D:\uploadPath\album
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-3dgs.ps1" -NoPause %*
set "EXIT_CODE=%ERRORLEVEL%"
echo.
if not "%EXIT_CODE%"=="0" (
  echo 安装失败，退出码: %EXIT_CODE%
) else (
  echo 安装结束。请重启 start.bat 使配置生效。
)
echo.
pause
exit /b %EXIT_CODE%
