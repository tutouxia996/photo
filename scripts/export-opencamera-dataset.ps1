# 将 OpenCamera Sensors 视频+IMU 导出为简单数据集目录（供后续 VIO / VIGS 使用）
# 用法：
#   powershell -File scripts\export-opencamera-dataset.ps1 -Video "C:\...\xxx.mp4" -ImuDir "C:\...\20261222_161027" -OutDir "C:\...\dataset_out"
param(
  [Parameter(Mandatory = $true)][string]$Video,
  [Parameter(Mandatory = $true)][string]$ImuDir,
  [string]$OutDir = ""
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path -LiteralPath $Video)) { throw "视频不存在: $Video" }
if (-not (Test-Path -LiteralPath $ImuDir)) { throw "IMU 目录不存在: $ImuDir" }
if (-not $OutDir) {
  $OutDir = Join-Path ([Environment]::GetFolderPath("Desktop")) ("opencamera_dataset_" + (Get-Date -Format "yyyyMMdd_HHmmss"))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$rgb = Join-Path $OutDir "rgb"
$imu = Join-Path $OutDir "imu"
New-Item -ItemType Directory -Force -Path $rgb, $imu | Out-Null

Copy-Item -LiteralPath $Video -Destination (Join-Path $OutDir ([IO.Path]::GetFileName($Video))) -Force
Get-ChildItem -LiteralPath $ImuDir -Filter "*.csv" -File | ForEach-Object {
  Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $imu $_.Name) -Force
}

@"
# OpenCamera Sensors export
video=$([IO.Path]::GetFileName($Video))
imu_dir=imu/
format=opencamera_csv
gyro=x,y,z,timestamp_ns
accel=x,y,z,timestamp_ns
timestamps=one_ns_per_frame
note=Use with VIO/VIGS after converting timestamps to seconds; camera-IMU extrinsics not included.
"@ | Set-Content -LiteralPath (Join-Path $OutDir "README.txt") -Encoding UTF8

Write-Host "Exported: $OutDir"
Write-Host "  video + imu/*.csv"
