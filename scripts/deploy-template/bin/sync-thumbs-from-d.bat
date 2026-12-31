@echo off
setlocal EnableExtensions

REM 把历史 D:\uploadPath\album\cache\thumb 合并到部署机当前 thumbPath（默认 E:）
REM 不覆盖 E 上已有更新文件（/XO）；缺文件才拷。跑完重启 start.bat。

set "SRC=D:\uploadPath\album\cache\thumb"
set "DST=E:\uploadPath\album\cache\thumb"

echo.
echo ===== sync thumbs D -^> E =====
echo From: %SRC%
echo To:   %DST%
echo.

if not exist "%SRC%" (
  echo [ERROR] Source missing: %SRC%
  goto fail
)
if not exist "%DST%" (
  echo [INFO] Creating %DST%
  mkdir "%DST%" 2>nul
)

echo Running robocopy /E /XO ...
robocopy "%SRC%" "%DST%" /E /XO /R:1 /W:1 /NFL /NDL /NP
set "RC=%ERRORLEVEL%"
REM robocopy: 0-7 success-ish; ^>=8 failure
if %RC% GEQ 8 (
  echo [ERROR] robocopy failed, exit=%RC%
  goto fail
)

echo.
echo [OK] Sync finished ^(robocopy exit=%RC%^). Restart bin\start.bat.
echo Keep album.thumbPath = E:/uploadPath/album/cache/thumb
goto end

:fail
set "RC=1"
echo.
echo ===== SYNC FAILED =====

:end
echo.
pause
exit /b %RC%
