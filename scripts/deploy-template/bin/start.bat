@echo off
setlocal EnableExtensions EnableDelayedExpansion

REM ============================================================
REM  Optional: set FFMPEG_DIR. Otherwise auto-detect E:/D:/C:.
REM ============================================================
set "FFMPEG_DIR="
REM 16GB 机建议 6g：多目录并行缩略图曾用 2g 触发 OutOfMemoryError，扫一半退出
set "JAVA_HEAP=-Xms2g -Xmx6g -XX:+UseG1GC"
REM ============================================================

echo.
echo ===== album start.bat =====
echo.

cd /d "%~dp0.."
if errorlevel 1 (
  echo [ERROR] Cannot find deploy root. Run from deploy-package\bin\start.bat
  goto fail
)
set "BIN_DIR=%CD%"
echo Deploy dir: %BIN_DIR%

set "JAVA_CMD="
if defined JAVA_HOME (
  if exist "%JAVA_HOME%\bin\java.exe" set "JAVA_CMD=%JAVA_HOME%\bin\java.exe"
)
if not defined JAVA_CMD (
  where java >nul 2>&1
  if not errorlevel 1 set "JAVA_CMD=java"
)
if not defined JAVA_CMD (
  echo [ERROR] Java not found. Install JDK 8+ and set JAVA_HOME.
  goto fail
)
echo Java: %JAVA_CMD%
"%JAVA_CMD%" -version
echo.

if not exist "%BIN_DIR%\lib\sq-admin-server.jar" (
  echo [ERROR] Missing lib\sq-admin-server.jar
  goto fail
)

netstat -ano | findstr ":18080" | findstr "LISTENING" >nul 2>&1
if not errorlevel 1 (
  echo [ERROR] Port 18080 is in use. Kill old Java process first.
  goto fail
)

if not exist "%BIN_DIR%\resources" mkdir "%BIN_DIR%\resources"

if not defined FFMPEG_DIR if exist "E:\ffmpeg\bin\ffmpeg.exe" set "FFMPEG_DIR=E:\ffmpeg\bin"
if not defined FFMPEG_DIR if exist "D:\ffmpeg\bin\ffmpeg.exe" set "FFMPEG_DIR=D:\ffmpeg\bin"
if not defined FFMPEG_DIR if exist "C:\ffmpeg\bin\ffmpeg.exe" set "FFMPEG_DIR=C:\ffmpeg\bin"

if defined FFMPEG_DIR if exist "%FFMPEG_DIR%\ffmpeg.exe" (
  set "PATH=%FFMPEG_DIR%;%PATH%"
  echo FFmpeg: %FFMPEG_DIR%
) else (
  echo [WARN] FFmpeg not found ^(tried E:/D:/C:/ffmpeg/bin^)
)

REM Fix YAML stale paths (E:/相册网站-部署包/...)
if exist "%BIN_DIR%\bin\fix-local-paths.ps1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%BIN_DIR%\bin\fix-local-paths.ps1" -DeployRoot "%BIN_DIR%"
)

REM Build pipeline path from deploy root (no ASCII env file; Chinese path OK via delayed expansion)
set "PIPELINE_WIN=%BIN_DIR%\splat-worker\run_pipeline.ps1"
set "STREET_WIN=%BIN_DIR%\splat-worker\run_pipeline_street.ps1"
if not exist "%PIPELINE_WIN%" (
  echo [ERROR] Missing pipeline: %PIPELINE_WIN%
  goto fail
)
set "PIPELINE_SCRIPT=%PIPELINE_WIN:\=/%"
set "STREET_SCRIPT=%STREET_WIN:\=/%"

set "EXTRA_CONFIG="
if exist "%BIN_DIR%\resources\application-local.yml" (
  set "EXTRA_CONFIG=--spring.config.additional-location=file:%BIN_DIR%/resources/"
  echo Found application-local.yml
) else (
  echo [WARN] No resources\application-local.yml
)

REM CLI overrides beat JAR classpath application-local.yml (highest priority)
set "SPLAT_OVERRIDES=--album.splat.pipeline-script=!PIPELINE_SCRIPT!"
if exist "%STREET_WIN%" (
  set "SPLAT_OVERRIDES=!SPLAT_OVERRIDES! --album.splat.street-pipeline-script=!STREET_SCRIPT!"
)
echo Pipeline: !PIPELINE_SCRIPT!

echo.
echo Starting server...
echo URL: http://127.0.0.1:18080/#/login
echo Profile: mysql-deploy,local
echo Heap: %JAVA_HEAP%
echo Wait 30-60 seconds for: Started AdminApplication
echo.

cd /d "%BIN_DIR%\lib"
if errorlevel 1 (
  echo [ERROR] Cannot enter lib folder
  goto fail
)

"%JAVA_CMD%" -server %JAVA_HEAP% -Dloader.path=. -jar sq-admin-server.jar --spring.profiles.active=mysql-deploy,local %EXTRA_CONFIG% %SPLAT_OVERRIDES%
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
  echo.
  echo [FAILED] Java exit code %EXIT_CODE%
  echo If OutOfMemoryError during scan, raise JAVA_HEAP ^(e.g. -Xmx6g^) and scan one path at a time.
)

goto end

:fail
set "EXIT_CODE=1"
echo.
echo ===== START FAILED =====

:end
echo.
pause
exit /b %EXIT_CODE%
