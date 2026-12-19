@echo off
setlocal EnableExtensions
cd /d "%~dp0"

if not exist "config.local.bat" (
  echo [错误] 缺少 config.local.bat
  exit /b 1
)
call "%~dp0config.local.bat"

set "JOB_DIR=%SPLAT_ROOT%\%JOB_ID%"
set "PLY=%JOB_DIR%\brush_export\point_cloud.ply"

if not exist "%PLY%" (
  echo [错误] 未找到导出: %PLY%
  echo 请先在 Brush 中导出到该路径（文件名须为 point_cloud.ply）。
  exit /b 1
)

(
  echo {
  echo   "jobId": "%JOB_ID%",
  echo   "status": "ready",
  echo   "step": "done",
  echo   "ply": "brush_export/point_cloud.ply",
  echo   "cover": "cover.jpg",
  echo   "updatedAt": "%DATE% %TIME%"
  echo }
) > "%JOB_DIR%\status.json"

echo 已标记 ready: %JOB_DIR%
exit /b 0
