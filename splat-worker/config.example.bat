@echo off
REM 复制本文件为 config.local.bat 后按本机修改。
REM config.local.bat 不要提交到 git。

REM ---------- 本机工具 ----------
set "FFMPEG=D:\ffmpeg\bin\ffmpeg.exe"
set "FFPROBE=D:\ffmpeg\bin\ffprobe.exe"
set "COLMAP=D:\tools\COLMAP\bin\colmap.exe"
REM 若只有 GUI 包、没有独立 colmap.exe，可改用 COLMAP.bat 所在目录，并改 02 脚本调用方式。

REM Brush 为 GUI，无需在此填写；解压到例如 D:\tools\brush\

REM ---------- 产物根目录（与相册 cache 并列）----------
set "SPLAT_ROOT=D:\uploadPath\album\cache\splat\jobs"

REM ---------- 本次任务 ----------
REM jobId 建议：photoId 或 日期_短名，勿含空格
set "JOB_ID=demo_001"
REM 相册里已有视频的本机绝对路径
set "VIDEO_PATH=D:\uploadPath\album\upload\example.mp4"
REM 可选备注（写入 source.txt）
set "PHOTO_ID="
set "NOTE=1050ti-poc"

REM ---------- 1050 Ti 降配（起步值，可再降）----------
REM 目标抽帧数量（按视频时长均匀取样）
set "TARGET_FRAMES=60"
REM 抽帧长边像素（720 更稳；能跑完再试 960/1080）
set "FRAME_MAX_SIDE=720"
REM jpg 质量 2~31，数字越小越清晰、文件越大
set "JPEG_QUALITY=3"
