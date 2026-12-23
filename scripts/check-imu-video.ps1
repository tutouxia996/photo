# 检查 OpenCamera Sensors 视频与 IMU 侧车是否对齐
# 用法：
#   powershell -File scripts\check-imu-video.ps1
#   powershell -File scripts\check-imu-video.ps1 -Root "C:\Users\...\Desktop\测试视频"
param(
  [string]$Root = "",
  [string]$Ffprobe = ""
)

$ErrorActionPreference = "Stop"

function Write-Ok([string]$m) { Write-Host "[OK] $m" -ForegroundColor Green }
function Write-Warn([string]$m) { Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Write-Fail([string]$m) { Write-Host "[FAIL] $m" -ForegroundColor Red }

if (-not $Root) {
  $desk = [Environment]::GetFolderPath("Desktop")
  $Root = Join-Path $desk ([char]0x6d4b + [char]0x8bd5 + [char]0x89c6 + [char]0x9891) # 测试视频
}
if (-not (Test-Path -LiteralPath $Root)) {
  throw "目录不存在: $Root"
}

if (-not $Ffprobe) {
  foreach ($c in @(
      "ffprobe",
      "E:\ffmpeg\bin\ffprobe.exe",
      "D:\ffmpeg\bin\ffprobe.exe",
      "C:\ffmpeg\bin\ffprobe.exe"
    )) {
    if ($c -eq "ffprobe") {
      $cmd = Get-Command ffprobe -ErrorAction SilentlyContinue
      if ($cmd) { $Ffprobe = $cmd.Source; break }
    } elseif (Test-Path -LiteralPath $c) {
      $Ffprobe = $c; break
    }
  }
}

function Get-VideoStem([string]$name) {
  $base = [IO.Path]::GetFileNameWithoutExtension($name)
  return $base
}

function Get-ImuStem([string]$fileName) {
  $base = [IO.Path]::GetFileNameWithoutExtension($fileName)
  $base = [regex]::Replace($base, '(?i)(_imu_timestamps|_timestamps|gyro|accel|magnetic|magnetometer|_imu|_gyro|_accel)$', '')
  return $base
}

function Get-DurationSec([string]$path) {
  if (-not $Ffprobe) { return $null }
  try {
    $raw = & $Ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 $path 2>$null
    if ($raw) { return [double]$raw.ToString().Trim() }
  } catch {}
  return $null
}

Write-Host ""
Write-Host "===== IMU / Video check =====" -ForegroundColor Cyan
Write-Host "Root: $Root"
if ($Ffprobe) { Write-Host "ffprobe: $Ffprobe" } else { Write-Warn "未找到 ffprobe，跳过视频时长检查" }
Write-Host ""

$videos = @(Get-ChildItem -LiteralPath $Root -File -Include *.mp4,*.mov,*.mkv,*.avi -ErrorAction SilentlyContinue)
if ($videos.Count -eq 0) {
  $videos = @(Get-ChildItem -LiteralPath $Root -File | Where-Object { $_.Extension -match '(?i)\.(mp4|mov|mkv|avi)$' })
}
$imuDirs = @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue)

$csvFiles = @()
foreach ($d in $imuDirs) {
  $csvFiles += @(Get-ChildItem -LiteralPath $d.FullName -Filter *.csv -File -ErrorAction SilentlyContinue)
}
$csvFiles += @(Get-ChildItem -LiteralPath $Root -Filter *.csv -File -ErrorAction SilentlyContinue)

if ($videos.Count -eq 0) { Write-Fail "未找到视频" }
if ($csvFiles.Count -eq 0) { Write-Fail "未找到 CSV" }

$groups = @{}
foreach ($c in $csvFiles) {
  $stem = Get-ImuStem $c.Name
  if (-not $groups.ContainsKey($stem)) { $groups[$stem] = New-Object System.Collections.ArrayList }
  [void]$groups[$stem].Add($c)
}

Write-Host "Videos: $($videos.Count)"
Write-Host "IMU stems: $($groups.Count)"
Write-Host ""

$exit = 0
foreach ($v in $videos) {
  $vStem = Get-VideoStem $v.Name
  $matchedStem = $null
  if ($groups.ContainsKey($vStem)) {
    $matchedStem = $vStem
  } else {
    foreach ($k in $groups.Keys) {
      if ($vStem -like "*$k*" -or $k -like "*$vStem*" -or $v.Name -like "*$k*") {
        $matchedStem = $k
        break
      }
    }
    # OpenCamera 文件夹名常为 yyyyMMdd_HHmmss，视频为 VID_yyyyMMdd_HHmmss
    if (-not $matchedStem -and $vStem -match '(\d{8}_\d{6})') {
      $dt = $Matches[1]
      foreach ($k in $groups.Keys) {
        if ($k -like "*$dt*") { $matchedStem = $k; break }
      }
    }
  }

  Write-Host "---- $($v.Name) ----"
  $dur = Get-DurationSec $v.FullName
  if ($null -ne $dur) {
    Write-Host ("  duration: {0:N1}s" -f $dur)
  }

  if (-not $matchedStem) {
    Write-Fail "  未匹配到 IMU（请保持视频名含 VID_时间戳，或与 csv 同 stem）"
    $exit = 1
    continue
  }

  $files = @($groups[$matchedStem])
  $names = $files | ForEach-Object { $_.Name }
  Write-Ok "  matched stem: $matchedStem"
  Write-Host "  files: $($names -join ', ')"

  $hasGyro = $false; $hasAccel = $false; $hasTs = $false
  $gyroN = 0; $accelN = 0; $tsN = 0
  foreach ($f in $files) {
    $n = $f.Name.ToLowerInvariant()
    $lines = @(Get-Content -LiteralPath $f.FullName | Where-Object { $_ -and $_.Trim() }).Count
    if ($n -match 'gyro') { $hasGyro = $true; $gyroN = $lines }
    if ($n -match 'accel') { $hasAccel = $true; $accelN = $lines }
    if ($n -match 'timestamp') { $hasTs = $true; $tsN = $lines }
  }

  if ($hasGyro) { Write-Ok "  gyro lines: $gyroN" } else { Write-Fail "  缺少 gyro.csv"; $exit = 1 }
  if ($hasAccel) { Write-Ok "  accel lines: $accelN" } else { Write-Fail "  缺少 accel.csv"; $exit = 1 }
  if ($hasTs) {
    Write-Ok "  frame timestamps: $tsN"
    if ($null -ne $dur -and $dur -gt 1 -and $tsN -gt 0) {
      $fps = $tsN / $dur
      Write-Host ("  approx fps: {0:N2}" -f $fps)
      if ($fps -lt 8 -or $fps -gt 120) {
        Write-Warn "  帧率异常，请确认 timestamps 是否为视频帧时间戳"
      }
    }
  } else {
    Write-Warn "  缺少 *_timestamps.csv / *_imu_timestamps.csv（建议保留，便于对齐）"
  }

  if ($hasGyro -and $hasAccel -and $gyroN -gt 0 -and $accelN -gt 0) {
    $ratio = [Math]::Abs($gyroN - $accelN) / [Math]::Max($gyroN, $accelN)
    if ($ratio -gt 0.05) {
      Write-Warn "  gyro/accel 行数差偏大 ($gyroN vs $accelN)"
    }
  }
}

Write-Host ""
if ($exit -eq 0) {
  Write-Ok "检查完成：可用于后续 IMU 导入"
} else {
  Write-Fail "检查完成：存在问题，请按上方 FAIL/WARN 处理"
}
exit $exit
