@echo off
setlocal EnableExtensions
cd /d "%~dp0"

if not exist "config.local.bat" (
  echo [错误] 请先复制 config.example.bat 为 config.local.bat 并填写路径。
  exit /b 1
)
call "%~dp0config.local.bat"

if not exist "%COLMAP%" (
  echo [错误] 找不到 colmap: %COLMAP%
  echo 请安装 COLMAP Windows 包，并在 config.local.bat 中设置 COLMAP 为 colmap.exe 全路径。
  exit /b 1
)

set "JOB_DIR=%SPLAT_ROOT%\%JOB_ID%"
set "WORK=%JOB_DIR%\colmap"
set "IMAGES=%WORK%\images"
set "DB=%WORK%\database.db"
set "SPARSE=%WORK%\sparse"

if not exist "%IMAGES%\frame_00001.jpg" (
  echo [错误] 未找到抽帧结果，请先运行 01_extract_frames.bat
  exit /b 1
)

(
  echo {
  echo   "jobId": "%JOB_ID%",
  echo   "status": "running",
  echo   "step": "colmap",
  echo   "updatedAt": "%DATE% %TIME%"
  echo }
) > "%JOB_DIR%\status.json"

echo === COLMAP 工作区: %WORK% ===
if exist "%DB%" del /f /q "%DB%"
if exist "%SPARSE%" rd /s /q "%SPARSE%"
mkdir "%SPARSE%" 2>nul

echo [1/4] feature_extractor (COLMAP 4.x CPU)
"%COLMAP%" feature_extractor ^
  --database_path "%DB%" ^
  --image_path "%IMAGES%" ^
  --ImageReader.single_camera 1 ^
  --FeatureExtraction.use_gpu 0
if errorlevel 1 goto :fail

echo [2/4] exhaustive_matcher (CPU)
"%COLMAP%" exhaustive_matcher ^
  --database_path "%DB%" ^
  --FeatureMatching.use_gpu 0
if errorlevel 1 goto :fail

echo [3/4] mapper
"%COLMAP%" mapper ^
  --database_path "%DB%" ^
  --image_path "%IMAGES%" ^
  --output_path "%SPARSE%"
if errorlevel 1 goto :fail

REM 多数情况输出在 sparse\0
if not exist "%SPARSE%\0\cameras.bin" (
  echo [警告] 未找到 sparse\0\cameras.bin，请打开 COLMAP GUI 检查重建是否成功。
  goto :fail
)

echo [4/4] 可选: 转文本模型便于排查
"%COLMAP%" model_converter ^
  --input_path "%SPARSE%\0" ^
  --output_path "%SPARSE%\0" ^
  --output_type TXT >nul 2>&1

(
  echo {
  echo   "jobId": "%JOB_ID%",
  echo   "status": "running",
  echo   "step": "colmap_ready",
  echo   "colmapSparse": "colmap/sparse/0",
  echo   "updatedAt": "%DATE% %TIME%"
  echo }
) > "%JOB_DIR%\status.json"

echo.
echo COLMAP 完成: %SPARSE%\0
echo 下一步: 打开 Brush，按 03_hint_brush.txt 加载本目录并训练导出。
echo Brush 工程根目录请选: %WORK%
echo   （需含 images\ 与 sparse\0\）
exit /b 0

:fail
(
  echo {
  echo   "jobId": "%JOB_ID%",
  echo   "status": "failed",
  echo   "step": "colmap",
  echo   "error": "colmap failed",
  echo   "updatedAt": "%DATE% %TIME%"
  echo }
) > "%JOB_DIR%\status.json"
echo [错误] COLMAP 失败。换更稳的短视频，或减少运动/提高重叠后再试。
exit /b 1
