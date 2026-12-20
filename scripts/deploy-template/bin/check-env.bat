@echo off & setlocal
chcp 65001 >nul
cd /d %~dp0..

echo ===== 相册网站环境检查 =====
echo.

echo [1] Java
java -version 2>&1
if errorlevel 1 (echo    FAIL) else (echo    OK)
echo.

echo [2] 端口 18080
netstat -ano | findstr ":18080" | findstr "LISTENING" >nul 2>&1
if %errorlevel%==0 (
    echo    WARN - 已被占用
    netstat -ano | findstr ":18080"
) else (
    echo    OK
)
echo.

echo [3] Redis 6388
powershell -NoProfile -Command "if ((Test-NetConnection 127.0.0.1 -Port 6388 -WarningAction SilentlyContinue).TcpTestSucceeded) { exit 0 } else { exit 1 }"
if errorlevel 1 (echo    FAIL) else (echo    OK)
echo.

echo [4] MySQL 3306
powershell -NoProfile -Command "if ((Test-NetConnection 127.0.0.1 -Port 3306 -WarningAction SilentlyContinue).TcpTestSucceeded) { exit 0 } else { exit 1 }"
if errorlevel 1 (echo    FAIL) else (echo    OK)
echo.

echo [5] application-mysql-deploy.yml
if exist "resources\application-mysql-deploy.yml" (echo    OK) else (echo    FAIL)
if exist "resources\application-local.yml" (echo    OK - application-local.yml) else (echo    WARN - 可选)
echo.

echo [6] ffmpeg
if exist "E:\ffmpeg\bin\ffmpeg.exe" (echo    OK) else (echo    WARN - 可运行 bin\install-3dgs.bat)
echo.

echo [7] 本机 3D (COLMAP / Brush / Worker)
if exist "E:\tools\COLMAP\bin\colmap.exe" (echo    OK COLMAP) else (echo    WARN COLMAP - 可运行 bin\install-3dgs.bat)
if exist "E:\tools\brush\brush_app.exe" (echo    OK Brush) else if exist "E:\tools\brush\brush.exe" (echo    OK Brush) else (echo    WARN Brush)
if exist "splat-worker\run_pipeline.ps1" (echo    OK Worker) else (echo    WARN Worker)
echo.

pause
