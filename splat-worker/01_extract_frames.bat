@echo off
setlocal EnableExtensions
cd /d "%~dp0"

if not exist "config.local.bat" (
  echo [错误] 请先复制 config.example.bat 为 config.local.bat 并填写路径。
  exit /b 1
)
call "%~dp0config.local.bat"

if not exist "%FFMPEG%" (
  echo [错误] 找不到 ffmpeg: %FFMPEG%
  exit /b 1
)
if not exist "%VIDEO_PATH%" (
  echo [错误] 找不到视频: %VIDEO_PATH%
  exit /b 1
)
if "%JOB_ID%"=="" (
  echo [错误] JOB_ID 不能为空
  exit /b 1
)

set "JOB_DIR=%SPLAT_ROOT%\%JOB_ID%"
set "FRAMES=%JOB_DIR%\frames"
set "EXPORT=%JOB_DIR%\brush_export"

echo === 任务目录: %JOB_DIR% ===
mkdir "%FRAMES%" 2>nul
mkdir "%EXPORT%" 2>nul
mkdir "%JOB_DIR%\colmap\images" 2>nul

(
  echo video=%VIDEO_PATH%
  echo photoId=%PHOTO_ID%
  echo note=%NOTE%
  echo created=%DATE% %TIME%
) > "%JOB_DIR%\source.txt"

(
  echo {
  echo   "jobId": "%JOB_ID%",
  echo   "status": "running",
  echo   "step": "extract_frames",
  echo   "videoPath": "%VIDEO_PATH:\=\\%",
  echo   "photoId": "%PHOTO_ID%",
  echo   "updatedAt": "%DATE% %TIME%"
  echo }
) > "%JOB_DIR%\status.json"

REM 用 ffprobe 取时长（秒），失败则退回固定 fps
set "DURATION="
for /f "usebackq delims=" %%A in (`"%FFPROBE%" -v error -show_entries format^=duration -of default^=noprint_wrappers^=1:nokey^=1 "%VIDEO_PATH%" 2^>nul`) do set "DURATION=%%A"

set "FPS=1"
if defined DURATION (
  REM 近似：TARGET_FRAMES / duration；批处理不做浮点，用 ffmpeg fps 滤镜字符串由 PowerShell 算
  for /f "usebackq delims=" %%F in (`powershell -NoProfile -Command "$d=[double]'%DURATION%'; if($d -le 0){1}else{[math]::Max(0.05,[math]::Round(%TARGET_FRAMES%/$d,4))}"`) do set "FPS=%%F"
)

echo 时长≈%DURATION%s  目标帧=%TARGET_FRAMES%  fps≈%FPS%  长边≤%FRAME_MAX_SIDE%

REM scale: 长边限制；抽帧；写 frame_00001.jpg ...
"%FFMPEG%" -y -i "%VIDEO_PATH%" -vf "fps=%FPS%,scale='if(gt(iw,ih),%FRAME_MAX_SIDE%,-2)':'if(gt(iw,ih),-2,%FRAME_MAX_SIDE%)'" -q:v %JPEG_QUALITY% "%FRAMES%\frame_%%05d.jpg"
if errorlevel 1 (
  echo [错误] ffmpeg 抽帧失败
  (
    echo {
    echo   "jobId": "%JOB_ID%",
    echo   "status": "failed",
    echo   "step": "extract_frames",
    echo   "error": "ffmpeg failed",
    echo   "updatedAt": "%DATE% %TIME%"
    echo }
  ) > "%JOB_DIR%\status.json"
  exit /b 1
)

REM 封面：第一帧
copy /y "%FRAMES%\frame_00001.jpg" "%JOB_DIR%\cover.jpg" >nul 2>&1

REM 同步到 COLMAP images（拷贝，避免 junction 权限问题）
echo 同步 frames -^> colmap\images ...
del /q "%JOB_DIR%\colmap\images\*.jpg" 2>nul
copy /y "%FRAMES%\*.jpg" "%JOB_DIR%\colmap\images\" >nul

set /a COUNT=0
for %%F in ("%FRAMES%\*.jpg") do set /a COUNT+=1
echo 抽帧完成: %COUNT% 张

(
  echo {
  echo   "jobId": "%JOB_ID%",
  echo   "status": "running",
  echo   "step": "frames_ready",
  echo   "frameCount": %COUNT%,
  echo   "frameMaxSide": %FRAME_MAX_SIDE%,
  echo   "updatedAt": "%DATE% %TIME%"
  echo }
) > "%JOB_DIR%\status.json"

echo.
echo 下一步: 02_run_colmap.bat
exit /b 0
