# 相册本机 3DGS 管线：抽帧 → COLMAP → Brush CLI
# 默认自动检测 NVIDIA 显卡并适配抽帧/训练参数；COLMAP 是否走 GPU 取决于二进制是否带 CUDA。
param(
  [Parameter(Mandatory = $true)][string]$JobDir,
  [Parameter(Mandatory = $true)][string]$VideoPath,
  [string]$PhotoId = "",
  [string]$Ffmpeg = "ffmpeg",
  [string]$Ffprobe = "ffprobe",
  [string]$Colmap = "",
  [string]$Brush = "",
  # 以下为手动覆盖；AutoAdapt 开启且值为 0 时由显卡档位自动填
  [int]$TargetFrames = 0,
  [int]$FrameMaxSide = 0,
  [int]$MaxSplats = 0,
  [int]$TotalSteps = 0,
  [int]$MaxResolution = 0,
  [string]$BrushExtraArgs = "",
  [int]$JpegQuality = 3,
  # 用 1/0 而非 true/false：Java ProcessBuilder 传字符串 "true" 会导致布尔参数绑定失败
  [int]$AutoAdapt = 1,
  # 强制 COLMAP：auto / cpu / gpu
  [ValidateSet("auto", "cpu", "gpu")]
  [string]$ColmapDevice = "auto",
  # 质量档：fast / balanced / fine（对齐 OOOSplat 思路）
  [ValidateSet("fast", "balanced", "fine")]
  [string]$Quality = "balanced",
  # 素材类型：auto 时按分辨率推断是否全景 ERP（约 2:1）
  [ValidateSet("auto", "perspective", "pano")]
  [string]$InputType = "auto",
  # Brush 显存不足时自动降点重试次数
  [int]$BrushRetry = 1,
  # 附加视频路径，用 | 分隔（补拍/多段合并进同一场景）
  [string]$ExtraVideos = "",
  # OpenCamera Sensors 等 IMU 侧车目录（含 gyro/accel/timestamps csv）
  [string]$ImuDir = "",
  # 深度与法线辅助（OoOSplat MoGe-2）：1=有引擎则开，0=关
  [int]$GeometryAssist = 1,
  # OOOSplat 安装根目录（含 engines/brush 与 engines/inference）
  [string]$OooSplatRoot = "D:/OOOSplat"
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 全局进度（0-100），供 Write-Status 写入 status.json；前端轮询展示
$script:JobProgress = 0

function Write-JobLog {
  param([string]$Line)
  if ([string]::IsNullOrWhiteSpace($JobDir)) { return }
  try {
    if (-not (Test-Path -LiteralPath $JobDir)) {
      New-Item -ItemType Directory -Force -Path $JobDir | Out-Null
    }
    $logPath = Join-Path $JobDir "job.log"
    $ts = (Get-Date).ToString("HH:mm:ss")
    $text = ("[{0}] {1}" -f $ts, $Line)
    Add-Content -LiteralPath $logPath -Value $text -Encoding UTF8 -ErrorAction SilentlyContinue
  } catch {}
}

function Write-Step {
  param([string]$Line, [int]$Progress = -1)
  if ($Progress -ge 0) {
    $script:JobProgress = [Math]::Max(0, [Math]::Min(100, $Progress))
    Write-Host ("[PROGRESS] {0}" -f $script:JobProgress)
  }
  # 只打 stdout：Java drain 会写入 job.log，避免双边重复
  Write-Host $Line
}

function Write-Status {
  param(
    [string]$Status,
    [string]$Step,
    [string]$Message = "",
    [object]$Extra = $null,
    [int]$Progress = -1
  )
  if ($Progress -ge 0) {
    $script:JobProgress = [Math]::Max(0, [Math]::Min(100, $Progress))
  }
  $obj = [ordered]@{
    status    = $Status
    step      = $Step
    message   = $Message
    photoId   = $PhotoId
    progress  = [int]$script:JobProgress
    updatedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
  }
  if ($null -ne $Extra) {
    foreach ($k in $Extra.Keys) { $obj[$k] = $Extra[$k] }
  }
  $json = ($obj | ConvertTo-Json -Compress)
  if (-not (Test-Path -LiteralPath $JobDir)) {
    New-Item -ItemType Directory -Force -Path $JobDir | Out-Null
  }
  $statusPath = Join-Path $JobDir "status.json"
  [System.IO.File]::WriteAllText($statusPath, $json, (New-Object System.Text.UTF8Encoding $false))
  if (-not [string]::IsNullOrWhiteSpace($Message)) {
    Write-Host ("[STATUS] {0} ({1}%) {2}" -f $Step, $script:JobProgress, $Message)
  }
  Write-Host ("[PROGRESS] {0}" -f $script:JobProgress)
}

function Fail {
  param([string]$Message)
  Write-Step "[STEP] failed: $Message"
  Write-Status -Status "failed" -Step "failed" -Message $Message -Progress $script:JobProgress -Extra @{ error = $Message }
  # 中间产物由 Java finally 统一清掉（需先留下 status.json / job.log 供读失败原因）
  exit 1
}

function Clear-JobKeepPlyOnly {
  param([string]$Dir, [string]$PlySource)
  $finalPly = Join-Path $Dir "point_cloud.ply"
  if (-not [string]::IsNullOrWhiteSpace($PlySource) -and (Test-Path -LiteralPath $PlySource)) {
    $srcFull = (Get-Item -LiteralPath $PlySource).FullName
    $dstFull = [System.IO.Path]::GetFullPath($finalPly)
    if ($srcFull -ne $dstFull) {
      Copy-Item -LiteralPath $PlySource -Destination $finalPly -Force
    }
  }
  # 保留 status.json / job.log，便于前端展示进度摘要与任务日志
  Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -ieq "point_cloud.ply" -or $_.Name -ieq "status.json" -or $_.Name -ieq "job.log" -or $_.Name -ieq "cover.jpg") { return }
    Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function Get-GpuInfo {
  $info = [ordered]@{
    hasNvidia   = $false
    name        = ""
    vramMb      = 0
    computeCap  = 0.0
    source      = "none"
  }
  try {
    $line = & nvidia-smi --query-gpu=name,memory.total,compute_cap --format=csv,noheader,nounits 2>$null |
      Select-Object -First 1
    if ($line) {
      $parts = ($line.ToString().Trim() -split ',') | ForEach-Object { $_.Trim() }
      if ($parts.Count -ge 2) {
        $info.hasNvidia = $true
        $info.name = $parts[0]
        $info.vramMb = [int]([double]$parts[1])
        if ($parts.Count -ge 3) {
          $info.computeCap = [double]$parts[2]
        }
        $info.source = "nvidia-smi"
        return $info
      }
    }
  } catch {}

  try {
    $gpus = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -and $_.Name -notmatch 'Microsoft Basic|Remote|Virtual' }
    $nv = $gpus | Where-Object { $_.Name -match 'NVIDIA|GeForce|Quadro|RTX|GTX' } | Select-Object -First 1
    if ($nv) {
      $info.hasNvidia = $true
      $info.name = $nv.Name
      # AdapterRAM 常不可靠/溢出，仅作粗估
      if ($nv.AdapterRAM -and $nv.AdapterRAM -gt 0) {
        $mb = [int]([math]::Round([double]$nv.AdapterRAM / 1MB))
        if ($mb -gt 0 -and $mb -lt 128000) { $info.vramMb = $mb }
      }
      $info.source = "wmi"
      return $info
    }
    $any = $gpus | Select-Object -First 1
    if ($any) {
      $info.name = $any.Name
      $info.source = "wmi"
    }
  } catch {}
  return $info
}

function Test-ColmapHasCuda {
  param([string]$ColmapExe)
  try {
    $out = & $ColmapExe -h 2>&1 | Out-String
    if ($out -match 'without CUDA') { return $false }
    if ($out -match 'with CUDA' -or $out -match '\bCUDA\b') { return $true }
  } catch {}
  # 路径名启发
  if ($ColmapExe -match 'nocuda') { return $false }
  if ($ColmapExe -match 'cuda') { return $true }
  return $false
}

function Get-AdaptProfile {
  param($Gpu, [bool]$ColmapCuda)
  # 档位按显存；Brush 用 WebGPU，有 NVIDIA 即可受益
  $vram = [int]$Gpu.vramMb
  $tier = "cpu"
  if ($Gpu.hasNvidia) {
    if ($vram -gt 0 -and $vram -lt 5000) { $tier = "gpu4" }
    elseif ($vram -lt 7000) { $tier = "gpu6" }
    elseif ($vram -lt 10000) { $tier = "gpu8" }
    elseif ($vram -lt 14000) { $tier = "gpu12" }
    else { $tier = "gpu16" }
  }

  # 抽帧对齐 OoOSplat：按目标 FPS，不再用「总张数」硬砍（难片会丢中间重叠）
  # 质量优先：低显存用「够用的点数 + 更多步数 + 高分辨率」，禁止一上来糊档；
  # Brush 爆显存时只缓降点数、尽量保住分辨率与步数（见后方 quality-first retry）
  switch ($tier) {
    "gpu4" {
      $p = @{
        tier = $tier; targetFrames = 90; frameMaxSide = 1080; maxResolution = 1080
        # 4GB WebGPU 直接上 100 万点常直接 OOM→应急点云（看起来像没生成）
        # 用 60 万点 + 更长训练，观感接近 8G；内存不够再缓降点数
        maxSplats = 600000; totalSteps = 28000
        targetFps = 8.0; bridgeFps = 12.0; colmapMaxSide = 1600; colmapMaxFeats = 8192
        brushRetryBoost = 8
        brushMaxFramesCap = 96
        qualityFirstBrush = $true
      }
    }
    "gpu6" {
      $p = @{
        tier = $tier; targetFrames = 90; frameMaxSide = 1080; maxResolution = 1080
        maxSplats = 800000; totalSteps = 22000
        targetFps = 8.0; bridgeFps = 12.0; colmapMaxSide = 1600; colmapMaxFeats = 8192
        brushRetryBoost = 5
        brushMaxFramesCap = 120
        qualityFirstBrush = $true
      }
    }
    "gpu8" {
      $p = @{
        tier = $tier; targetFrames = 90; frameMaxSide = 1080; maxResolution = 1080
        maxSplats = 1000000; totalSteps = 15000
        targetFps = 8.0; bridgeFps = 12.0; colmapMaxSide = 1600; colmapMaxFeats = 8192
        brushRetryBoost = 1
      }
    }
    "gpu12" {
      $p = @{
        tier = $tier; targetFrames = 120; frameMaxSide = 1280; maxResolution = 1280
        maxSplats = 2000000; totalSteps = 20000
        targetFps = 8.0; bridgeFps = 12.0; colmapMaxSide = 1600; colmapMaxFeats = 8192
      }
    }
    "gpu16" {
      $p = @{
        tier = $tier; targetFrames = 150; frameMaxSide = 1600; maxResolution = 1600
        maxSplats = 3000000; totalSteps = 30000
        targetFps = 12.0; bridgeFps = 15.0; colmapMaxSide = 3200; colmapMaxFeats = 16384
      }
    }
    default {
      $p = @{
        tier = "cpu"; targetFrames = 90; frameMaxSide = 1080; maxResolution = 1080
        maxSplats = 1000000; totalSteps = 15000
        targetFps = 8.0; bridgeFps = 12.0; colmapMaxSide = 1600; colmapMaxFeats = 8192
        brushRetryBoost = 3
      }
    }
  }

  if (-not $p.ContainsKey("brushRetryBoost")) { $p.brushRetryBoost = 1 }

  # COLMAP：仅当二进制带 CUDA 且有 NVIDIA 时用 GPU
  $useGpu = $false
  if ($ColmapCuda -and $Gpu.hasNvidia) {
    # 老架构也能跑部分 CUDA SIFT；失败时脚本会回退 CPU
    $useGpu = $true
  }
  $p.colmapUseGpu = $useGpu
  $p.colmapCudaBuild = $ColmapCuda
  return $p
}

Write-Step "[STEP] init jobDir=$JobDir" -Progress 1
Write-Status -Status "running" -Step "init" -Message "任务已启动" -Progress 1
if (-not (Test-Path -LiteralPath $VideoPath)) {
  Fail "视频不存在: $VideoPath"
}
New-Item -ItemType Directory -Force -Path $JobDir | Out-Null
# 新任务清空旧日志
$__log = Join-Path $JobDir "job.log"
if (Test-Path -LiteralPath $__log) { Remove-Item -LiteralPath $__log -Force -ErrorAction SilentlyContinue }
Write-JobLog "[STEP] init jobDir=$JobDir"
$framesDir = Join-Path $JobDir "frames"
$colmapDir = Join-Path $JobDir "colmap"
$imagesDir = Join-Path $colmapDir "images"
$sparseDir = Join-Path $colmapDir "sparse"
$exportDir = Join-Path $JobDir "brush_export"
New-Item -ItemType Directory -Force -Path $framesDir, $imagesDir, $sparseDir, $exportDir | Out-Null

# ----- 0) 显卡检测与参数适配 -----
$gpu = Get-GpuInfo
$colmapCuda = $false
if (-not [string]::IsNullOrWhiteSpace($Colmap) -and (Test-Path -LiteralPath $Colmap)) {
  $colmapCuda = Test-ColmapHasCuda -ColmapExe $Colmap
}
$profile = Get-AdaptProfile -Gpu $gpu -ColmapCuda $colmapCuda

if ($ColmapDevice -eq "cpu") { $profile.colmapUseGpu = $false }
elseif ($ColmapDevice -eq "gpu") {
  if (-not $colmapCuda) {
    Write-Host "[WARN] 请求 GPU 但 COLMAP 为 nocuda 构建，改用 CPU"
    $profile.colmapUseGpu = $false
  } elseif (-not $gpu.hasNvidia) {
    Write-Host "[WARN] 未检测到 NVIDIA，COLMAP 改用 CPU"
    $profile.colmapUseGpu = $false
  } else {
    $profile.colmapUseGpu = $true
  }
}

$doAutoAdapt = ($AutoAdapt -ne 0)
if ($doAutoAdapt) {
  if ($TargetFrames -le 0) { $TargetFrames = [int]$profile.targetFrames }
  if ($FrameMaxSide -le 0) { $FrameMaxSide = [int]$profile.frameMaxSide }
  if ($MaxSplats -le 0) { $MaxSplats = [int]$profile.maxSplats }
  if ($TotalSteps -le 0) { $TotalSteps = [int]$profile.totalSteps }
  if ($MaxResolution -le 0) { $MaxResolution = [int]$profile.maxResolution }
} else {
  if ($TargetFrames -le 0) { $TargetFrames = 60 }
  if ($FrameMaxSide -le 0) { $FrameMaxSide = 720 }
  if ($MaxSplats -le 0) { $MaxSplats = 300000 }
  if ($TotalSteps -le 0) { $TotalSteps = 7000 }
  if ($MaxResolution -le 0) { $MaxResolution = 720 }
}

# 质量档位（对齐 OoOSplat）：快 6/9、均衡 8/12、精细 12/15 FPS
$q = ($Quality + "").ToLowerInvariant()
$TargetFps = [double]$profile.targetFps
$BridgeFps = [double]$profile.bridgeFps
$ColmapMaxSide = [int]$profile.colmapMaxSide
$ColmapMaxFeats = [int]$profile.colmapMaxFeats
switch ($q) {
  "fast" {
    $TargetFps = 6.0; $BridgeFps = 9.0
    $ColmapMaxSide = 1200; $ColmapMaxFeats = 4096
    $FrameMaxSide = [Math]::Max(480, [int][Math]::Round($FrameMaxSide * 0.85))
    $MaxSplats = [Math]::Max(80000, [int][Math]::Round($MaxSplats * 0.55))
    $TotalSteps = [Math]::Max(3000, [int][Math]::Round($TotalSteps * 0.55))
    $MaxResolution = [Math]::Max(480, [int][Math]::Round($MaxResolution * 0.85))
  }
  "fine" {
    $TargetFps = 12.0; $BridgeFps = 15.0
    $ColmapMaxSide = 3200; $ColmapMaxFeats = 16384
    $FrameMaxSide = [Math]::Min(1920, [int][Math]::Round($FrameMaxSide * 1.15))
    $MaxSplats = [int][Math]::Round($MaxSplats * 1.35)
    $TotalSteps = [int][Math]::Round($TotalSteps * 1.4)
    $MaxResolution = [Math]::Min(1600, [int][Math]::Round($MaxResolution * 1.15))
  }
  default {
    $q = "balanced"
    $TargetFps = 8.0; $BridgeFps = 12.0
    $ColmapMaxSide = 1600; $ColmapMaxFeats = 8192
  }
}
# 兼容旧 TargetFrames：由 FPS×时长估算，供日志/状态展示
$TargetFrames = [Math]::Max(30, [int][Math]::Round($TargetFps * 40))

# 探测是否全景 ERP（约 2:1）
$videoW = 0; $videoH = 0
try {
  $sizeRaw = & $Ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x $VideoPath 2>$null
  if ($sizeRaw) {
    $wh = $sizeRaw.ToString().Trim() -split 'x'
    if ($wh.Count -ge 2) {
      $videoW = [int]$wh[0]
      $videoH = [int]$wh[1]
    }
  }
} catch {}
$isPano = $false
if ($InputType -eq "pano") { $isPano = $true }
elseif ($InputType -eq "perspective") { $isPano = $false }
elseif ($videoW -gt 0 -and $videoH -gt 0) {
  $ar = [double]$videoW / [double]$videoH
  if ($ar -ge 1.9 -and $ar -le 2.15) { $isPano = $true }
}

$gpuSummary = "gpu=$($gpu.name); vramMb=$($gpu.vramMb); cc=$($gpu.computeCap); tier=$($profile.tier); quality=$q; pano=$isPano; colmapGpu=$($profile.colmapUseGpu); colmapCudaBuild=$colmapCuda; frames=$TargetFrames; side=$FrameMaxSide; splats=$MaxSplats; steps=$TotalSteps"
Write-Step "[STEP] gpu_adapt $gpuSummary" -Progress 5
@"
$gpuSummary
source=$($gpu.source)
autoAdapt=$doAutoAdapt
inputType=$InputType
videoSize=${videoW}x${videoH}
"@ | Set-Content -LiteralPath (Join-Path $JobDir "gpu_profile.txt") -Encoding UTF8

@"
video=$VideoPath
photoId=$PhotoId
created=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
$gpuSummary
"@ | Set-Content -LiteralPath (Join-Path $JobDir "source.txt") -Encoding UTF8

Write-Status -Status "running" -Step "gpu_adapt" -Message $gpuSummary -Progress 5 -Extra @{
  gpuName       = $gpu.name
  vramMb        = $gpu.vramMb
  tier          = $profile.tier
  quality       = $q
  pano          = $isPano
  colmapUseGpu  = $profile.colmapUseGpu
  targetFrames  = $TargetFrames
  frameMaxSide  = $FrameMaxSide
  maxSplats     = $MaxSplats
  totalSteps    = $TotalSteps
}

# ----- 1) 抽帧（主视频 + 可选附加段） -----
$videoList = New-Object System.Collections.Generic.List[string]
[void]$videoList.Add($VideoPath)
if (-not [string]::IsNullOrWhiteSpace($ExtraVideos)) {
  foreach ($p in ($ExtraVideos -split '\|')) {
    $t = ($p + "").Trim()
    if ([string]::IsNullOrWhiteSpace($t)) { continue }
    if (-not (Test-Path -LiteralPath $t)) {
      Fail "附加视频不存在: $t"
    }
    $full = (Get-Item -LiteralPath $t).FullName
    if ($full -ieq (Get-Item -LiteralPath $VideoPath).FullName) { continue }
    if (-not ($videoList | Where-Object { $_ -ieq $full })) {
      [void]$videoList.Add($full)
    }
  }
}
$videoCount = $videoList.Count
$imuEnabled = (-not [string]::IsNullOrWhiteSpace($ImuDir)) -and (Test-Path -LiteralPath $ImuDir)
Write-Status -Status "running" -Step "extract_frames" -Message ("正在均匀抽帧（{0} 段，{1} FPS，长边 {2}，对齐 OoOSplat）" -f $videoCount, $TargetFps, $FrameMaxSide) -Progress 8
Write-Step "[STEP] extract_frames videos=$videoCount fps=$TargetFps bridgeFps=$BridgeFps imuMeta=$imuEnabled" -Progress 8

function Get-PlanExtractFps {
  param(
    [double]$DurationSec,
    [double]$WantFps,
    [int]$MinFrames = 30,
    [int]$MaxFrames = 4500
  )
  if ($DurationSec -lt 0.5) { $DurationSec = 0.5 }
  $fps = [Math]::Max(0.05, $WantFps)
  # 短视频抬到至少 MinFrames；不超过源时长能给出的帧、也不超过 MaxFrames
  $need = $MinFrames / $DurationSec
  if ($need -gt $fps) { $fps = $need }
  $cap = $MaxFrames / $DurationSec
  if ($fps -gt $cap) { $fps = $cap }
  return [Math]::Round($fps, 4)
}

function Get-VideoDurationSec {
  param([string]$Path)
  try {
    $raw = & $Ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $Path 2>$null
    if ($raw) {
      $d = [double]$raw.ToString().Trim()
      if ($d -gt 0) { return $d }
    }
  } catch {}
  return 60.0
}

function Find-ImuCsv {
  param([string]$Dir, [string[]]$Needles)
  if (-not (Test-Path -LiteralPath $Dir)) { return $null }
  $files = @(Get-ChildItem -LiteralPath $Dir -Filter "*.csv" -File -ErrorAction SilentlyContinue)
  foreach ($n in $Needles) {
    $hit = $files | Where-Object { $_.Name -match $n } | Select-Object -First 1
    if ($hit) { return $hit.FullName }
  }
  return $null
}

function Read-ImuTimestampsNs {
  param([string]$Path)
  $list = New-Object System.Collections.Generic.List[double]
  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $list }
  foreach ($line in Get-Content -LiteralPath $Path) {
    $t = ($line + "").Trim()
    if (-not $t) { continue }
    $parts = $t -split '[,\s]+'
    $val = $parts[-1]
    try { [void]$list.Add([double]$val) } catch {}
  }
  return $list
}

function Read-GyroSamples {
  param([string]$Path)
  $list = New-Object System.Collections.Generic.List[object]
  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $list }
  foreach ($line in Get-Content -LiteralPath $Path) {
    $t = ($line + "").Trim()
    if (-not $t) { continue }
    $p = $t -split ','
    if ($p.Count -lt 4) { continue }
    try {
      $list.Add([pscustomobject]@{
        x = [double]$p[0]; y = [double]$p[1]; z = [double]$p[2]; t = [double]$p[3]
      })
    } catch {}
  }
  return $list
}

# 按陀螺仪角增量选帧号（0-based），避免逐秒 seek
function Select-FrameIndicesByImu {
  param(
    [System.Collections.IList]$FrameTsNs,
    [System.Collections.IList]$Gyro,
    [int]$TargetCount,
    [double]$MinDeg = 3.5,
    [double]$MaxDeg = 10.0,
    [double]$MaxGapSec = 1.2
  )
  $keep = New-Object System.Collections.Generic.List[int]
  if ($null -eq $FrameTsNs -or $FrameTsNs.Count -lt 8 -or $null -eq $Gyro -or $Gyro.Count -lt 20) {
    return $keep
  }
  $n = $FrameTsNs.Count
  $gi = 0
  $cumDeg = 0.0
  $lastKeep = 0
  [void]$keep.Add(0)
  for ($i = 1; $i -lt $n; $i++) {
    $ta = [double]$FrameTsNs[$i - 1]
    $tb = [double]$FrameTsNs[$i]
    while ($gi -lt ($Gyro.Count - 1) -and [double]$Gyro[$gi].t -lt $ta) { $gi++ }
    $j = $gi
    $seg = 0.0
    while ($j -lt ($Gyro.Count - 1) -and [double]$Gyro[$j].t -le $tb) {
      $dt = ([double]$Gyro[$j + 1].t - [double]$Gyro[$j].t) / 1e9
      if ($dt -gt 0 -and $dt -lt 0.05) {
        $wx = [double]$Gyro[$j].x; $wy = [double]$Gyro[$j].y; $wz = [double]$Gyro[$j].z
        $w = [Math]::Sqrt($wx * $wx + $wy * $wy + $wz * $wz)
        $seg += $w * $dt
      }
      $j++
    }
    $gi = [Math]::Max($gi, $j - 1)
    $cumDeg += ($seg * 180.0 / [Math]::PI)
    $gapSec = ($tb - [double]$FrameTsNs[$lastKeep]) / 1e9
    if ($cumDeg -ge $MinDeg -or $gapSec -ge $MaxGapSec) {
      if ($cumDeg -gt $MaxDeg -and ($i - $lastKeep) -gt 2) {
        $mid = [int][Math]::Floor(($lastKeep + $i) / 2)
        if ($mid -gt $lastKeep -and $mid -lt $i) { [void]$keep.Add($mid) }
      }
      [void]$keep.Add($i)
      $lastKeep = $i
      $cumDeg = 0.0
    }
  }
  if ($keep[$keep.Count - 1] -ne ($n - 1)) { [void]$keep.Add($n - 1) }

  if ($TargetCount -gt 8 -and $keep.Count -gt $TargetCount) {
    $picked = New-Object System.Collections.Generic.List[int]
    for ($k = 0; $k -lt $TargetCount; $k++) {
      $idx = [int][Math]::Round($k * ($keep.Count - 1) / ($TargetCount - 1))
      $v = $keep[$idx]
      if ($picked.Count -eq 0 -or $picked[$picked.Count - 1] -ne $v) { [void]$picked.Add($v) }
    }
    return $picked
  }
  return $keep
}

# 按帧号批量抽出（每批最多 40 个，避免命令行过长）；失败返回 0
function Extract-FramesByIndices {
  param(
    [string]$Video,
    [string]$OutDir,
    [System.Collections.IList]$Indices,
    [int]$MaxSide,
    [int]$Q
  )
  if ($null -eq $Indices -or $Indices.Count -eq 0) { return 0 }
  $uniq = @(
    $Indices | ForEach-Object { [int]$_ } | Sort-Object -Unique
  )
  $tmpRoot = Join-Path $OutDir "_imu_batches"
  New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
  $batchSize = 40
  $written = 0
  $seq = 0
  for ($b = 0; $b -lt $uniq.Count; $b += $batchSize) {
    $end = [Math]::Min($b + $batchSize, $uniq.Count) - 1
    $chunk = $uniq[$b..$end]
    $sel = ($chunk | ForEach-Object { "eq(n\,$_)" }) -join "+"
    $batchDir = Join-Path $tmpRoot ("b{0:D3}" -f ($b / $batchSize))
    New-Item -ItemType Directory -Force -Path $batchDir | Out-Null
    $pattern = Join-Path $batchDir "t_%05d.jpg"
    $vf = "select='$sel',scale='if(gt(iw,ih),$MaxSide,-2)':'if(gt(iw,ih),-2,$MaxSide)'"
    & $Ffmpeg -y -i $Video -vf $vf -vsync 0 -q:v $Q $pattern
    if ($LASTEXITCODE -ne 0) {
      Write-Host "[WARN] IMU batch extract failed exit=$LASTEXITCODE"
      continue
    }
    $shots = @(Get-ChildItem -LiteralPath $batchDir -Filter "*.jpg" -File | Sort-Object Name)
    foreach ($s in $shots) {
      $seq++
      $dest = Join-Path $OutDir ("frame_{0:D5}.jpg" -f $seq)
      Move-Item -LiteralPath $s.FullName -Destination $dest -Force
      $written++
    }
  }
  Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
  return $written
}

# 写出 IMU 元数据供后续 VIO / 调试
$script:ImuUsed = $false
$script:ImuExtractOk = $false
$script:ImuPosePrior = $false
$script:ImuMeta = $null
if ($imuEnabled) {
  $gyroPath = Find-ImuCsv -Dir $ImuDir -Needles @('gyro')
  $accelPath = Find-ImuCsv -Dir $ImuDir -Needles @('accel')
  $tsPath = Find-ImuCsv -Dir $ImuDir -Needles @('_imu_timestamps', '_timestamps', 'timestamp')
  $imuMetaObj = [ordered]@{
    imuDir     = $ImuDir
    gyro       = $gyroPath
    accel      = $accelPath
    timestamps = $tsPath
  }
  $imuMetaObj | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $JobDir "imu_meta.json") -Encoding UTF8
  if ($gyroPath -and $tsPath) {
    $script:ImuUsed = $true
    $script:ImuMeta = @{ gyro = $gyroPath; ts = $tsPath }
    Write-Step "[STEP] imu_ready gyro=$([IO.Path]::GetFileName($gyroPath)) ts=$([IO.Path]::GetFileName($tsPath))" -Progress 7
  } else {
    Write-Host "[WARN] ImuDir 已给但缺少 gyro/timestamps，回退均匀抽帧"
  }
}

Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

# 均匀 FPS 抽帧（OoOSplat 风格）；IMU 只写元数据，不再用陀螺仪稀疏选帧（易丢重叠）
$script:ForcePoseFallback = $false
$script:EmergencyPlyOnly = $false
$script:EmergencyPly = $false
$script:ExtractFpsUsed = @()
$script:FirstFrameCount = 0
# 对齐 OoOSplat 精细量级：单段可达数千帧；多段按段均摊
$maxFramesBudget = switch ($q) {
  "fast" { if ($videoCount -gt 1) { 600 } else { 900 } }
  "fine" { if ($videoCount -gt 1) { 2800 } else { 4500 } }
  default { if ($videoCount -gt 1) { 1400 } else { 2400 } }
}

for ($vi = 0; $vi -lt $videoCount; $vi++) {
  $vPath = $videoList[$vi]
  $prefix = ("v{0:D2}_" -f $vi)
  $segDir = Join-Path $framesDir ("seg_{0:D2}" -f $vi)
  New-Item -ItemType Directory -Force -Path $segDir | Out-Null
  $duration = Get-VideoDurationSec -Path $vPath
  $segMax = [Math]::Max(30, [int][Math]::Floor($maxFramesBudget / [Math]::Max(1, $videoCount)))
  $fps = Get-PlanExtractFps -DurationSec $duration -WantFps $TargetFps -MinFrames 30 -MaxFrames $segMax
  $script:ExtractFpsUsed += $fps
  $vf = "fps=$fps,scale='if(gt(iw,ih),$FrameMaxSide,-2)':'if(gt(iw,ih),-2,$FrameMaxSide)'"
  $framePattern = Join-Path $segDir "frame_%05d.jpg"
  Write-Step "[STEP] extract seg=$vi duration=${duration}s fps=$fps -> $prefix" -Progress (8 + [Math]::Min(8, $vi + 1))
  & $Ffmpeg -y -i $vPath -vf $vf -q:v $JpegQuality $framePattern
  if ($LASTEXITCODE -ne 0) { Fail "ffmpeg 抽帧失败（第 $($vi+1) 段）exit=$LASTEXITCODE" }

  $segFrames = @(Get-ChildItem -LiteralPath $segDir -Filter "*.jpg" | Sort-Object Name)
  if ($segFrames.Count -lt 3) {
    Write-Host "[WARN] seg $vi frames=$($segFrames.Count) too few, skip seg"
    continue
  }
  if ($vi -eq 0) {
    Copy-Item -LiteralPath $segFrames[0].FullName -Destination (Join-Path $JobDir "cover.jpg") -Force
  }
  foreach ($f in $segFrames) {
    $destName = $prefix + $f.Name
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $framesDir $destName) -Force
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $imagesDir $destName) -Force
  }
}
$script:FirstFrameCount = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File).Count

$frames = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File | Sort-Object Name)
$copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
if ($copied.Count -lt 3) {
  Fail "抽帧过少 ($($copied.Count))，视频可能损坏"
} elseif ($copied.Count -lt 8) {
  Write-Host "[WARN] 抽帧偏少 ($($copied.Count))，仍继续强制出 3D"
}

$readyMsg = "抽帧完成 $($copied.Count) 张（均匀 $($TargetFps) FPS，$videoCount 段）"
Write-Status -Status "running" -Step "frames_ready" -Message $readyMsg -Progress 18 -Extra @{
  frameCount = $copied.Count
  videoCount = $videoCount
  targetFps  = $TargetFps
  tier       = $profile.tier
  quality    = $q
  pano       = $isPano
  imuUsed    = [bool]$script:ImuUsed
}
Write-Step "[STEP] frames_ready count=$($copied.Count) videos=$videoCount fps=$TargetFps pano=$isPano" -Progress 18

# ----- 1b) 全景 ERP → 立方体六面（透视）供 COLMAP/Brush -----
if ($isPano) {
  Write-Status -Status "running" -Step "pano_expand" -Message "检测到全景，正在展开为六面透视…" -Progress 20
  Write-Step "[STEP] pano_expand" -Progress 20
  $panoDir = Join-Path $JobDir "pano_faces"
  New-Item -ItemType Directory -Force -Path $panoDir | Out-Null
  Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  $faceIdx = 0
  foreach ($f in $frames) {
    $strip = Join-Path $panoDir ("strip_" + $f.BaseName + ".jpg")
    & $Ffmpeg -y -i $f.FullName -vf "v360=input=equirect:output=c6x1:interp=linear" -q:v $JpegQuality $strip 2>$null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $strip)) {
      Fail "全景展开失败（需要 ffmpeg 支持 v360 滤镜）。可改用普通透视视频，或把 InputType 设为 perspective。"
    }
    $probe = & $Ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x $strip 2>$null
    $sw = 0; $sh = 0
    if ($probe) {
      $pwh = $probe.ToString().Trim() -split 'x'
      if ($pwh.Count -ge 2) { $sw = [int]$pwh[0]; $sh = [int]$pwh[1] }
    }
    if ($sw -lt 6 -or $sh -le 0) { Fail "全景条带尺寸异常: $probe" }
    $faceW = [int][Math]::Floor($sw / 6)
    if ($faceW -lt 32) { Fail "全景单面过小: ${faceW}px" }
    $segPrefix = "v00_"
    if ($f.Name -match '^(v\d{2})_') { $segPrefix = $Matches[1] + "_" }
    for ($i = 0; $i -lt 6; $i++) {
      $faceIdx++
      # 保留 vXX_ 前缀，便于多段 GPS 定尺按段聚类相机中心
      $outName = ("{0}face_{1:D5}_{2}.jpg" -f $segPrefix, $faceIdx, $i)
      $outPath = Join-Path $imagesDir $outName
      $x = $i * $faceW
      & $Ffmpeg -y -i $strip -vf "crop=${faceW}:${sh}:${x}:0" -q:v $JpegQuality $outPath 2>$null
      if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outPath)) {
        Fail "全景切面失败 frame=$($f.Name) face=$i"
      }
    }
  }
  $copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" | Sort-Object Name)
  if ($copied.Count -lt 24) {
    Fail "全景展开后图像过少 ($($copied.Count))，请换更长全景视频或提高质量档"
  }
  Write-Status -Status "running" -Step "pano_ready" -Message "全景已展开为 $($copied.Count) 张透视面" -Progress 25 -Extra @{
    frameCount = $frames.Count
    faceCount  = $copied.Count
    pano       = $true
  }
  Write-Step "[STEP] pano_ready faces=$($copied.Count)" -Progress 25
}

# ----- 2) COLMAP -----
if ([string]::IsNullOrWhiteSpace($Colmap) -or -not (Test-Path -LiteralPath $Colmap)) {
  Fail "未配置或找不到 COLMAP: $Colmap"
}
Write-Status -Status "running" -Step "colmap" -Message "COLMAP 位姿估计中（use_gpu=$($profile.colmapUseGpu)$(if($isPano){', 全景六面'} else {''})）" -Progress 30
Write-Step "[STEP] colmap" -Progress 30

$db = Join-Path $colmapDir "database.db"
if (Test-Path -LiteralPath $db) { Remove-Item -LiteralPath $db -Force }
if (Test-Path -LiteralPath $sparseDir) { Remove-Item -LiteralPath $sparseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $sparseDir | Out-Null

function Invoke-Colmap {
  param([scriptblock]$Block)
  & $Block
  return $LASTEXITCODE
}

function Get-ColmapModelRegisteredCount {
  param([string]$ModelDir)
  if ([string]::IsNullOrWhiteSpace($ModelDir) -or -not (Test-Path -LiteralPath $ModelDir)) { return 0 }
  $txtDir = Join-Path $JobDir ("_cnt_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
  try {
    New-Item -ItemType Directory -Force -Path $txtDir | Out-Null
    & $Colmap model_converter --input_path $ModelDir --output_path $txtDir --output_type TXT 2>$null | Out-Null
    $imgTxt = Join-Path $txtDir "images.txt"
    if (-not (Test-Path -LiteralPath $imgTxt)) { return 0 }
    return @(Get-Content -LiteralPath $imgTxt | Where-Object {
      $_ -and ($_ -notmatch '^\s*#') -and ($_ -match '\.(jpg|jpeg|png|JPG|JPEG|PNG)\s*$')
    }).Count
  } catch {
    return 0
  } finally {
    Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function Select-BestSparseModel {
  param([string]$SparseRoot)
  $bestPath = $null
  $bestN = -1
  Get-ChildItem -LiteralPath $SparseRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $n = Get-ColmapModelRegisteredCount -ModelDir $_.FullName
    Write-Host "[STEP] sparse model $($_.Name) registered=$n"
    if ($n -gt $bestN) { $bestN = $n; $bestPath = $_.FullName }
  }
  return @{ path = $bestPath; registered = [Math]::Max(0, $bestN) }
}

# -LiteralPath 不能带 *；通配必须用 Get-ChildItem 再逐个 Copy
function Copy-JpgFiles {
  param(
    [Parameter(Mandatory = $true)][string]$FromDir,
    [Parameter(Mandatory = $true)][string]$ToDir
  )
  if (-not (Test-Path -LiteralPath $FromDir)) { return 0 }
  New-Item -ItemType Directory -Force -Path $ToDir | Out-Null
  $n = 0
  Get-ChildItem -LiteralPath $FromDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $ToDir $_.Name) -Force
    $n++
  }
  return $n
}

function Get-ImageSize {
  param([string]$Path)
  try {
    Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
    $img = [System.Drawing.Image]::FromFile($Path)
    $w = [int]$img.Width; $h = [int]$img.Height
    $img.Dispose()
    if ($w -gt 0 -and $h -gt 0) { return @{ w = $w; h = $h } }
  } catch {}
  return @{ w = 1280; h = 720 }
}

function Convert-RotToQuat {
  param($R)
  # R is 3x3 array of arrays; return qw,qx,qy,qz
  $m00 = $R[0][0]; $m01 = $R[0][1]; $m02 = $R[0][2]
  $m10 = $R[1][0]; $m11 = $R[1][1]; $m12 = $R[1][2]
  $m20 = $R[2][0]; $m21 = $R[2][1]; $m22 = $R[2][2]
  $tr = $m00 + $m11 + $m22
  if ($tr -gt 0) {
    $s = [Math]::Sqrt($tr + 1.0) * 2.0
    $qw = 0.25 * $s
    $qx = ($m21 - $m12) / $s
    $qy = ($m02 - $m20) / $s
    $qz = ($m10 - $m01) / $s
  } elseif ($m00 -gt $m11 -and $m00 -gt $m22) {
    $s = [Math]::Sqrt(1.0 + $m00 - $m11 - $m22) * 2.0
    $qw = ($m21 - $m12) / $s
    $qx = 0.25 * $s
    $qy = ($m01 + $m10) / $s
    $qz = ($m02 + $m20) / $s
  } elseif ($m11 -gt $m22) {
    $s = [Math]::Sqrt(1.0 + $m11 - $m00 - $m22) * 2.0
    $qw = ($m02 - $m20) / $s
    $qx = ($m01 + $m10) / $s
    $qy = 0.25 * $s
    $qz = ($m12 + $m21) / $s
  } else {
    $s = [Math]::Sqrt(1.0 + $m22 - $m00 - $m11) * 2.0
    $qw = ($m10 - $m01) / $s
    $qx = ($m02 + $m20) / $s
    $qy = ($m12 + $m21) / $s
    $qz = 0.25 * $s
  }
  $n = [Math]::Sqrt($qw*$qw + $qx*$qx + $qy*$qy + $qz*$qz)
  if ($n -lt 1e-12) { return @(1, 0, 0, 0) }
  return @(($qw / $n), ($qx / $n), ($qy / $n), ($qz / $n))
}

function Multiply-Rot {
  param($A, $B)
  $C = @(
    @(0.0, 0.0, 0.0),
    @(0.0, 0.0, 0.0),
    @(0.0, 0.0, 0.0)
  )
  for ($i = 0; $i -lt 3; $i++) {
    for ($j = 0; $j -lt 3; $j++) {
      $C[$i][$j] = $A[$i][0]*$B[0][$j] + $A[$i][1]*$B[1][$j] + $A[$i][2]*$B[2][$j]
    }
  }
  return $C
}

function New-RotFromAxisAngle {
  param([double]$ax, [double]$ay, [double]$az, [double]$angle)
  $c = [Math]::Cos($angle); $s = [Math]::Sin($angle); $t = 1.0 - $c
  return @(
    @( ($t*$ax*$ax + $c), ($t*$ax*$ay - $s*$az), ($t*$ax*$az + $s*$ay) ),
    @( ($t*$ax*$ay + $s*$az), ($t*$ay*$ay + $c), ($t*$ay*$az - $s*$ax) ),
    @( ($t*$ax*$az - $s*$ay), ($t*$ay*$az + $s*$ax), ($t*$az*$az + $c) )
  )
}

function Integrate-GyroToRotations {
  param(
    [System.Collections.IList]$Gyro,
    [double[]]$TargetNs
  )
  $idents = @(
    @(1.0, 0.0, 0.0),
    @(0.0, 1.0, 0.0),
    @(0.0, 0.0, 1.0)
  )
  $rots = New-Object System.Collections.Generic.List[object]
  if ($null -eq $Gyro -or $Gyro.Count -lt 2 -or $null -eq $TargetNs -or $TargetNs.Count -lt 1) {
    foreach ($t in $TargetNs) { [void]$rots.Add($idents) }
    return $rots
  }
  $R = $idents
  $gi = 0
  $ti = 0
  $tStart = [double]$Gyro[0].t
  if ($TargetNs[0] -lt $tStart) { $tStart = $TargetNs[0] }
  # 先对齐到第一个目标时刻
  while ($ti -lt $TargetNs.Count) {
    $target = $TargetNs[$ti]
    while ($gi -lt ($Gyro.Count - 1) -and [double]$Gyro[$gi + 1].t -le $target) {
      $dt = ([double]$Gyro[$gi + 1].t - [double]$Gyro[$gi].t) / 1e9
      if ($dt -gt 0 -and $dt -lt 0.05) {
        $wx = [double]$Gyro[$gi].x; $wy = [double]$Gyro[$gi].y; $wz = [double]$Gyro[$gi].z
        $w = [Math]::Sqrt($wx*$wx + $wy*$wy + $wz*$wz)
        if ($w -gt 1e-8) {
          $dR = New-RotFromAxisAngle ($wx / $w) ($wy / $w) ($wz / $w) ($w * $dt)
          $R = Multiply-Rot $dR $R
        }
      }
      $gi++
    }
    [void]$rots.Add($R)
    $ti++
  }
  return $rots
}

# COLMAP 视觉失败时：用 IMU 陀螺仪推姿态 + 匀速前向位移作先验，再 point_triangulator
# 注意：相机模型必须与 feature_extractor 默认的 SIMPLE_RADIAL 一致，否则 triangulator 会直接崩
function Invoke-ImuPosePriorFallback {
  param(
    [string]$ImagesDir,
    [string]$SparseDir,
    [string]$Database,
    [string]$ColmapExe,
    [string]$Video,
    [string]$GyroCsv,
    [string]$TsCsv,
    [int]$GpuFlag
  )
  $imgs = @(Get-ChildItem -LiteralPath $ImagesDir -Filter "*.jpg" -File | Sort-Object Name)
  if ($imgs.Count -lt 3) {
    Write-Host "[WARN] forced prior: images<$($imgs.Count) < 3"
    return $null
  }
  $gyro = @()
  $frameTs = @()
  if (-not [string]::IsNullOrWhiteSpace($GyroCsv) -and (Test-Path -LiteralPath $GyroCsv)) {
    $gyro = Read-GyroSamples -Path $GyroCsv
  }
  if (-not [string]::IsNullOrWhiteSpace($TsCsv) -and (Test-Path -LiteralPath $TsCsv)) {
    $frameTs = Read-ImuTimestampsNs -Path $TsCsv
  }
  $useGyro = ($gyro.Count -ge 50 -and $frameTs.Count -ge 3)
  $dur = Get-VideoDurationSec -Path $Video
  if ($dur -le 0) { $dur = [Math]::Max(1.0, $imgs.Count / 8.0) }

  $idents = @(
    @(1.0, 0.0, 0.0),
    @(0.0, 1.0, 0.0),
    @(0.0, 0.0, 1.0)
  )
  if ($useGyro) {
    $t0 = [double]$frameTs[0]
    $t1 = [double]$frameTs[$frameTs.Count - 1]
    $span = [Math]::Max(1e9, $t1 - $t0)
    $targetNs = New-Object double[] $imgs.Count
    for ($i = 0; $i -lt $imgs.Count; $i++) {
      $u = if ($imgs.Count -le 1) { 0.0 } else { $i / ($imgs.Count - 1) }
      $targetNs[$i] = $t0 + $u * $span
    }
    $rots = Integrate-GyroToRotations -Gyro $gyro -TargetNs $targetNs
    if ($rots.Count -ne $imgs.Count) {
      Write-Host "[WARN] IMU prior: rot mismatch; fall back to synthetic forward path"
      $useGyro = $false
    }
  }
  if (-not $useGyro) {
    Write-Host "[WARN] forced prior: synthetic forward path (no usable IMU gyro)"
    $rots = New-Object System.Collections.Generic.List[object]
    foreach ($ig in $imgs) { [void]$rots.Add($idents) }
  }

  $sz = Get-ImageSize -Path $imgs[0].FullName
  $f = [Math]::Max($sz.w, $sz.h) * 0.85
  $cx = $sz.w / 2.0
  $cy = $sz.h / 2.0
  # 步长：按视频时长粗略给米制感觉（任意尺度也行，Brush 更在乎相对位姿）
  $step = [Math]::Max(0.02, [Math]::Min(0.25, $dur / [Math]::Max(20, $imgs.Count)))

  $txtDir = Join-Path $JobDir "_imu_prior_txt"
  if (Test-Path -LiteralPath $txtDir) { Remove-Item -LiteralPath $txtDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $txtDir | Out-Null
  # SIMPLE_RADIAL: f cx cy k —— 与 COLMAP feature_extractor 默认一致（k=0）
  @(
    "# Camera list with one line of data per camera:",
    "#   CAMERA_ID, MODEL, WIDTH, HEIGHT, PARAMS[]",
    "1 SIMPLE_RADIAL $($sz.w) $($sz.h) $f $cx $cy 0.0"
  ) | Set-Content -LiteralPath (Join-Path $txtDir "cameras.txt") -Encoding ASCII

  # 沿轨迹撒种子点；images.txt 的 POINTS2D 必须与 points3D TRACK 对齐，否则新版 COLMAP converter 会崩
  $centers = New-Object System.Collections.Generic.List[object]
  $Cx = 0.0; $Cy = 0.0; $Cz = 0.0
  for ($i = 0; $i -lt $imgs.Count; $i++) {
    $R = $rots[$i]
    if ($i -gt 0) {
      $fx = $R[0][2]; $fy = $R[1][2]; $fz = $R[2][2]
      $Cx += $fx * $step
      $Cy += $fy * $step
      $Cz += $fz * $step
    }
    $tx = -($R[0][0]*$Cx + $R[0][1]*$Cy + $R[0][2]*$Cz)
    $ty = -($R[1][0]*$Cx + $R[1][1]*$Cy + $R[1][2]*$Cz)
    $tz = -($R[2][0]*$Cx + $R[2][1]*$Cy + $R[2][2]*$Cz)
    $q = Convert-RotToQuat $R
    [void]$centers.Add([pscustomobject]@{
      x = $Cx; y = $Cy; z = $Cz; R = $R
      tx = $tx; ty = $ty; tz = $tz
      qw = $q[0]; qx = $q[1]; qy = $q[2]; qz = $q[3]
      name = $imgs[$i].Name
      obs = New-Object System.Collections.Generic.List[string]
    })
  }

  $ptLines = New-Object System.Collections.Generic.List[string]
  [void]$ptLines.Add("# 3D point list with one line of data per point:")
  [void]$ptLines.Add("#   POINT3D_ID, X, Y, Z, R, G, B, ERROR, TRACK[] as (IMAGE_ID, POINT2D_IDX)")
  $pointId = 1
  $seedStride = [Math]::Max(1, [int][Math]::Floor($imgs.Count / 48))
  $depths = @(0.9, 1.8, 3.0)
  $offs = @(
    @{ ox = 0.0; oy = 0.0 },
    @{ ox = -0.4; oy = -0.25 },
    @{ ox = 0.4; oy = -0.25 },
    @{ ox = -0.4; oy = 0.25 },
    @{ ox = 0.4; oy = 0.25 }
  )
  for ($i = 0; $i -lt $imgs.Count; $i += $seedStride) {
    $c = $centers[$i]
    $R = $c.R
    $imgId = $i + 1
    foreach ($depth in $depths) {
      foreach ($o in $offs) {
        $lx = $o.ox * $depth; $ly = $o.oy * $depth; $lz = $depth
        $wx = $R[0][0]*$lx + $R[1][0]*$ly + $R[2][0]*$lz + $c.x
        $wy = $R[0][1]*$lx + $R[1][1]*$ly + $R[2][1]*$lz + $c.y
        $wz = $R[0][2]*$lx + $R[1][2]*$ly + $R[2][2]*$lz + $c.z
        # 投影到像素（SIMPLE_RADIAL k≈0）
        $u = $f * ($lx / $lz) + $cx
        $v = $f * ($ly / $lz) + $cy
        $obsIdx = $c.obs.Count
        [void]$c.obs.Add(("{0:G6} {1:G6} {2}" -f $u, $v, $pointId))
        [void]$ptLines.Add(("{0} {1:G9} {2:G9} {3:G9} 180 180 180 1.0 {4} {5}" -f `
          $pointId, $wx, $wy, $wz, $imgId, $obsIdx))
        $pointId++
      }
    }
  }

  # 强制包围盒非退化：Brush 在 extent≈0 时会 panic（min>max）
  $xs = @($centers | ForEach-Object { $_.x })
  $ys = @($centers | ForEach-Object { $_.y })
  $zs = @($centers | ForEach-Object { $_.z })
  $spanX = (($xs | Measure-Object -Maximum).Maximum - ($xs | Measure-Object -Minimum).Minimum)
  $spanY = (($ys | Measure-Object -Maximum).Maximum - ($ys | Measure-Object -Minimum).Minimum)
  $spanZ = (($zs | Measure-Object -Maximum).Maximum - ($zs | Measure-Object -Minimum).Minimum)
  $minSpan = 0.35
  if ($spanX -lt $minSpan -or $spanY -lt $minSpan -or $spanZ -lt $minSpan) {
    $mid = $centers[[int]($centers.Count / 2)]
    $pad = [Math]::Max($minSpan, [Math]::Max($step * 10, 0.5))
    foreach ($dx in @(-$pad, $pad)) {
      foreach ($dy in @(-$pad, $pad)) {
        foreach ($dz in @(($pad * 0.5), ($pad * 1.5))) {
          $obsIdx = $centers[0].obs.Count
          [void]$centers[0].obs.Add(("{0:G6} {1:G6} {2}" -f $cx, $cy, $pointId))
          [void]$ptLines.Add(("{0} {1:G9} {2:G9} {3:G9} 200 160 120 1.0 1 {4}" -f `
            $pointId, ($mid.x + $dx), ($mid.y + $dy), ($mid.z + $dz), $obsIdx))
          $pointId++
        }
      }
    }
    Write-Host "[WARN] IMU prior AABB too small span=($([Math]::Round($spanX,3)),$([Math]::Round($spanY,3)),$([Math]::Round($spanZ,3))); padded"
  }

  $imgLines = New-Object System.Collections.Generic.List[string]
  [void]$imgLines.Add("# Image list with two lines of data per image:")
  [void]$imgLines.Add("#   IMAGE_ID, QW, QX, QY, QZ, TX, TY, TZ, CAMERA_ID, NAME")
  [void]$imgLines.Add("#   POINTS2D[] as (X, Y, POINT3D_ID)")
  for ($i = 0; $i -lt $centers.Count; $i++) {
    $c = $centers[$i]
    $id = $i + 1
    [void]$imgLines.Add(("{0} {1:G9} {2:G9} {3:G9} {4:G9} {5:G9} {6:G9} {7:G9} 1 {8}" -f `
      $id, $c.qw, $c.qx, $c.qy, $c.qz, $c.tx, $c.ty, $c.tz, $c.name))
    if ($c.obs.Count -gt 0) {
      [void]$imgLines.Add(($c.obs -join ' '))
    } else {
      [void]$imgLines.Add("")
    }
  }
  $imgLines | Set-Content -LiteralPath (Join-Path $txtDir "images.txt") -Encoding ASCII
  $ptLines | Set-Content -LiteralPath (Join-Path $txtDir "points3D.txt") -Encoding ASCII
  Write-Host "[STEP] IMU prior poses=$($imgs.Count) seedPoints=$($pointId - 1) step=$([Math]::Round($step,4)) span=($([Math]::Round($spanX,3)),$([Math]::Round($spanY,3)),$([Math]::Round($spanZ,3)))"

  $outModel = Join-Path $SparseDir "0"
  if (Test-Path -LiteralPath $SparseDir) { Remove-Item -LiteralPath $SparseDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $outModel | Out-Null
  & $ColmapExe model_converter --input_path $txtDir --output_path $outModel --output_type BIN
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $outModel "cameras.bin"))) {
    Write-Host "[WARN] IMU prior model_converter failed exit=$LASTEXITCODE; retry empty points"
    # 退路：无种子点也能出位姿模型
    @(
      "# 3D point list with one line of data per point:",
      "#   POINT3D_ID, X, Y, Z, R, G, B, ERROR, TRACK[] as (IMAGE_ID, POINT2D_IDX)"
    ) | Set-Content -LiteralPath (Join-Path $txtDir "points3D.txt") -Encoding ASCII
    $imgLines2 = New-Object System.Collections.Generic.List[string]
    [void]$imgLines2.Add("# Image list with two lines of data per image:")
    [void]$imgLines2.Add("#   IMAGE_ID, QW, QX, QY, QZ, TX, TY, TZ, CAMERA_ID, NAME")
    [void]$imgLines2.Add("#   POINTS2D[] as (X, Y, POINT3D_ID)")
    for ($i = 0; $i -lt $centers.Count; $i++) {
      $c = $centers[$i]
      $id = $i + 1
      [void]$imgLines2.Add(("{0} {1:G9} {2:G9} {3:G9} {4:G9} {5:G9} {6:G9} {7:G9} 1 {8}" -f `
        $id, $c.qw, $c.qx, $c.qy, $c.qz, $c.tx, $c.ty, $c.tz, $c.name))
      [void]$imgLines2.Add("")
    }
    $imgLines2 | Set-Content -LiteralPath (Join-Path $txtDir "images.txt") -Encoding ASCII
    if (Test-Path -LiteralPath $outModel) { Remove-Item -LiteralPath $outModel -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $outModel | Out-Null
    & $ColmapExe model_converter --input_path $txtDir --output_path $outModel --output_type BIN
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $outModel "cameras.bin"))) {
      Write-Host "[WARN] IMU prior model_converter still failed exit=$LASTEXITCODE"
      return $null
    }
  }
  # 新版 COLMAP triangulator 与自建 frame 不兼容；位姿+种子点直接交给 Brush
  $reg = Get-ColmapModelRegisteredCount -ModelDir $outModel
  if ($reg -lt 1) { $reg = $imgs.Count }
  Write-Host "[STEP] forced prior ready registered=$reg useGyro=$useGyro seedPoints"
  return @{ path = $outModel; registered = $reg; images = $imgs.Count; triangulated = $false }
}

$gpuFlag = if ($profile.colmapUseGpu) { 1 } else { 0 }
# 全景六面朝向不同，不要强制 single_camera
$singleCam = if ($isPano) { 0 } else { 1 }
# 特征预算对齐 OoOSplat 档位（长边 / 每图特征数）
Write-Step "[STEP] feature_extractor use_gpu=$gpuFlag single_camera=$singleCam max_side=$ColmapMaxSide feats=$ColmapMaxFeats" -Progress 32
$code = Invoke-Colmap {
  & $Colmap feature_extractor --database_path $db --image_path $imagesDir `
    --ImageReader.single_camera $singleCam --FeatureExtraction.use_gpu $gpuFlag `
    --FeatureExtraction.max_image_size $ColmapMaxSide --FeatureExtraction.max_num_features $ColmapMaxFeats
}
if ($code -ne 0 -and $gpuFlag -eq 1) {
  Write-Step "[STEP] feature_extractor GPU failed, fallback CPU" -Progress 32
  $code = Invoke-Colmap {
    & $Colmap feature_extractor --database_path $db --image_path $imagesDir `
      --ImageReader.single_camera $singleCam --FeatureExtraction.use_gpu 0 `
      --FeatureExtraction.max_image_size $ColmapMaxSide --FeatureExtraction.max_num_features $ColmapMaxFeats
  }
}
$script:ForcePoseFallback = $false
if ($code -ne 0) {
  Write-Host "[WARN] feature_extractor failed exit=$code — will force pose fallback for 3D"
  $script:ForcePoseFallback = $true
}

# 视频：顺序匹配 overlap=10（OoOSplat）；多段或很少帧才穷举
$overlap = 10
$useExhaustive = ($videoCount -gt 1 -and $copied.Count -le 160) -or ($copied.Count -le 64)
if ($script:ForcePoseFallback) {
  Write-Host "[WARN] skip matcher/mapper — ForcePoseFallback already set"
  $mapperHardFail = $true
  $partialSalvage = $false
  $lowRegContinue = $false
  $model0 = $null
  $bestReg = 0
} elseif ($useExhaustive) {
  Write-Host "[STEP] exhaustive_matcher use_gpu=$gpuFlag (videos=$videoCount images=$($copied.Count))"
  $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag }
  if ($code -ne 0 -and $gpuFlag -eq 1) {
    Write-Host "[STEP] matcher GPU failed, fallback CPU"
    $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu 0 }
  }
  if ($code -ne 0) { Write-Host "[WARN] exhaustive_matcher failed exit=$code"; $script:ForcePoseFallback = $true }
} else {
  Write-Host "[STEP] sequential_matcher use_gpu=$gpuFlag overlap=$overlap"
  $code = Invoke-Colmap {
    & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag `
      --SequentialMatching.overlap $overlap --SequentialMatching.quadratic_overlap 1 `
     
  }
  if ($code -ne 0 -and $gpuFlag -eq 1) {
    Write-Host "[STEP] matcher GPU failed, fallback CPU"
    $code = Invoke-Colmap {
      & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu 0 `
        --SequentialMatching.overlap $overlap --SequentialMatching.quadratic_overlap 1 `
       
    }
  }
  if ($code -ne 0) { Write-Host "[WARN] sequential_matcher failed exit=$code"; $script:ForcePoseFallback = $true }
}

if (-not (Get-Variable -Name mapperHardFail -ErrorAction SilentlyContinue)) { $mapperHardFail = $false }
if (-not (Get-Variable -Name partialSalvage -ErrorAction SilentlyContinue)) { $partialSalvage = $false }
if (-not (Get-Variable -Name lowRegContinue -ErrorAction SilentlyContinue)) { $lowRegContinue = $false }
if (-not (Get-Variable -Name model0 -ErrorAction SilentlyContinue)) { $model0 = $null }
if (-not (Get-Variable -Name bestReg -ErrorAction SilentlyContinue)) { $bestReg = 0 }
if ($script:ForcePoseFallback) { $mapperHardFail = $true }

# 放宽前向运动/三角化角：手机边走边拍常见纯前向运动，默认会拒掉初始对
if (-not $script:ForcePoseFallback) {
Write-Host "[STEP] mapper (video-friendly)"
$code = Invoke-Colmap {
  & $Colmap mapper --database_path $db --image_path $imagesDir --output_path $sparseDir `
    --Mapper.multiple_models 1 `
    --Mapper.init_min_tri_angle 3 `
    --Mapper.init_max_forward_motion 1 `
    --Mapper.init_min_num_inliers 30 `
    --Mapper.abs_pose_min_num_inliers 12 `
    --Mapper.abs_pose_min_inlier_ratio 0.12 `
    --Mapper.filter_min_tri_angle 0.8 `
    --Mapper.min_num_matches 8
}
# 对齐 OoOSplat：注册率 <80% 用桥接 FPS 加密；≥4 张视觉位姿即可继续 Brush
$mapperHardFail = ($code -ne 0)
$partialSalvage = $false
$lowRegContinue = $false
if ($mapperHardFail) {
  Write-Step "[STEP] mapper failed exit=$code -> will bridge-fps densify" -Progress 38
  Write-Status -Status "running" -Step "bridge_frames" -Message "位姿初始化失败，正在按桥接 FPS 加密抽帧…" -Progress 38 -Extra @{
    frameCount = $copied.Count
  }
}

$pick = Select-BestSparseModel -SparseRoot $sparseDir
$model0 = $pick.path
$bestReg = [int]$pick.registered
}

$minRegHard = 4
$minRegGood = [Math]::Max($minRegHard, [int][Math]::Ceiling($copied.Count * 0.80))
$minReg = $minRegHard
$sfmNeedBridge = (-not $isPano) -and (
  $mapperHardFail -or
  [string]::IsNullOrWhiteSpace($model0) -or
  -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin")) -or
  ($bestReg -lt $minRegGood)
)

if ($sfmNeedBridge) {
  $firstN = [Math]::Max(8, [int]$script:FirstFrameCount)
  if ($firstN -lt 8) { $firstN = [Math]::Max(8, $copied.Count) }
  $bridgeCap = [Math]::Max($firstN + 1, [int][Math]::Ceiling($firstN * 1.20))
  if (-not $mapperHardFail) {
    Write-Step "[STEP] bridge_frames prevReg=$bestReg/$($copied.Count) goodMin=$minRegGood cap=$bridgeCap" -Progress 40
    Write-Status -Status "running" -Step "bridge_frames" -Message ("注册率不足（{0}/{1}），桥接加密抽帧（≤{2} 张）…" -f $bestReg, $copied.Count, $bridgeCap) -Progress 40 -Extra @{
      frameCount       = $copied.Count
      registeredImages = [Math]::Max(0, $bestReg)
    }
  }
  Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  Get-ChildItem -LiteralPath $framesDir -Directory -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

  for ($vi = 0; $vi -lt $videoCount; $vi++) {
    $vPath = $videoList[$vi]
    $prefix = ("v{0:D2}_" -f $vi)
    $segDir = Join-Path $framesDir ("seg_{0:D2}" -f $vi)
    New-Item -ItemType Directory -Force -Path $segDir | Out-Null
    $duration = Get-VideoDurationSec -Path $vPath
    $segCap = [Math]::Max(30, [int][Math]::Floor($bridgeCap / [Math]::Max(1, $videoCount)))
    $fps = Get-PlanExtractFps -DurationSec $duration -WantFps $BridgeFps -MinFrames 30 -MaxFrames $segCap
    $vf = "fps=$fps,scale='if(gt(iw,ih),$FrameMaxSide,-2)':'if(gt(iw,ih),-2,$FrameMaxSide)'"
    $framePattern = Join-Path $segDir "frame_%05d.jpg"
    Write-Host "[STEP] bridge extract seg=$vi fps=$fps cap=$segCap"
    & $Ffmpeg -y -i $vPath -vf $vf -q:v $JpegQuality $framePattern
    if ($LASTEXITCODE -ne 0) { Write-Host "[WARN] bridge extract failed seg=$vi"; $script:ForcePoseFallback = $true; break }
    $segFrames = @(Get-ChildItem -LiteralPath $segDir -Filter "*.jpg" | Sort-Object Name)
    if ($segFrames.Count -lt 5) { Write-Host "[WARN] bridge seg too few"; $script:ForcePoseFallback = $true; break }
    if ($vi -eq 0) {
      Copy-Item -LiteralPath $segFrames[0].FullName -Destination (Join-Path $JobDir "cover.jpg") -Force
    }
    foreach ($f in $segFrames) {
      $destName = $prefix + $f.Name
      Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $framesDir $destName) -Force
      Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $imagesDir $destName) -Force
    }
  }
  $frames = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File | Sort-Object Name)
  $copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
  if ($copied.Count -lt 3) { Write-Host "[WARN] bridge too few images"; $script:ForcePoseFallback = $true }

  if (Test-Path -LiteralPath $db) { Remove-Item -LiteralPath $db -Force }
  if (Test-Path -LiteralPath $sparseDir) { Remove-Item -LiteralPath $sparseDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $sparseDir | Out-Null

  $retrySingleCam = 1
  Write-Status -Status "running" -Step "colmap_retry" -Message "桥接补帧后重新位姿估计（$($copied.Count) 张）…" -Progress 45 -Extra @{
    frameCount = $copied.Count
  }
  $code = Invoke-Colmap {
    & $Colmap feature_extractor --database_path $db --image_path $imagesDir `
      --ImageReader.single_camera $retrySingleCam --FeatureExtraction.use_gpu $gpuFlag `
      --FeatureExtraction.max_image_size $ColmapMaxSide --FeatureExtraction.max_num_features $ColmapMaxFeats
  }
  if ($code -ne 0 -and $gpuFlag -eq 1) {
    $code = Invoke-Colmap {
      & $Colmap feature_extractor --database_path $db --image_path $imagesDir `
        --ImageReader.single_camera $retrySingleCam --FeatureExtraction.use_gpu 0 `
        --FeatureExtraction.max_image_size $ColmapMaxSide --FeatureExtraction.max_num_features $ColmapMaxFeats
    }
  }
  if ($code -ne 0) { Write-Host "[WARN] bridge feature_extractor failed"; $script:ForcePoseFallback = $true }

  if ($copied.Count -le 120) {
    Write-Host "[STEP] bridge exhaustive_matcher images=$($copied.Count)"
    $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag }
    if ($code -ne 0 -and $gpuFlag -eq 1) {
      $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu 0 }
    }
  } else {
    Write-Host "[STEP] bridge sequential_matcher overlap=10 images=$($copied.Count)"
    $code = Invoke-Colmap {
      & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag `
        --SequentialMatching.overlap 10 --SequentialMatching.quadratic_overlap 1
    }
    if ($code -ne 0 -and $gpuFlag -eq 1) {
      $code = Invoke-Colmap {
        & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu 0 `
          --SequentialMatching.overlap 10 --SequentialMatching.quadratic_overlap 1
      }
    }
  }
  if ($code -ne 0) { Write-Host "[WARN] bridge matcher failed"; $script:ForcePoseFallback = $true }

  $code = Invoke-Colmap {
    & $Colmap mapper --database_path $db --image_path $imagesDir --output_path $sparseDir `
      --Mapper.multiple_models 1 `
      --Mapper.init_min_tri_angle 2 `
      --Mapper.init_max_forward_motion 1 `
      --Mapper.init_min_num_inliers 20 `
      --Mapper.abs_pose_min_num_inliers 8 `
      --Mapper.abs_pose_min_inlier_ratio 0.10 `
      --Mapper.filter_min_tri_angle 0.5 `
      --Mapper.min_num_matches 6
  }
  if ($code -eq 0) {
    $pick = Select-BestSparseModel -SparseRoot $sparseDir
    $model0 = $pick.path
    $bestReg = [int]$pick.registered
  } else {
    Write-Step "[STEP] bridge mapper exit=$code, will try window salvage" -Progress 48
    $model0 = $null
    $bestReg = 0
  }
}

# 仅当视觉位姿 < 硬门槛时才分段；≥8 张则像 OoOSplat 一样继续训
$needWindow = (-not $isPano) -and (
  [string]::IsNullOrWhiteSpace($model0) -or
  -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin")) -or
  ($bestReg -lt $minRegHard)
)
if ($needWindow) {
  Write-Step "[STEP] window_salvage prevReg=$bestReg/$($copied.Count)" -Progress 48
  Write-Status -Status "running" -Step "window_salvage" -Message "全片位姿不足，正在分段抢救同一视频…" -Progress 48 -Extra @{
    frameCount       = $copied.Count
    registeredImages = [Math]::Max(0, $bestReg)
  }

  $allImgs = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
  if ($allImgs.Count -lt 16) {
    Write-Host "[WARN] too few images for window salvage ($($allImgs.Count))"; $script:ForcePoseFallback = $true
  }
  $winSize = [Math]::Min(48, $allImgs.Count)
  $stride = [Math]::Max(12, [int][Math]::Floor($winSize / 2))
  $winBestReg = 0
  $winBestSparse = $null
  $winBestFiles = @()
  $winWork = Join-Path $JobDir "_window_work"
  if (Test-Path -LiteralPath $winWork) { Remove-Item -LiteralPath $winWork -Recurse -Force -ErrorAction SilentlyContinue }
  New-Item -ItemType Directory -Force -Path $winWork | Out-Null

  for ($start = 0; $start -lt $allImgs.Count; $start += $stride) {
    $end = [Math]::Min($start + $winSize, $allImgs.Count) - 1
    $count = $end - $start + 1
    if ($count -lt 16) { break }
    $slice = $allImgs[$start..$end]
    $wImg = Join-Path $winWork ("img_{0:D3}" -f $start)
    $wSparse = Join-Path $winWork ("sp_{0:D3}" -f $start)
    $wDb = Join-Path $winWork ("db_{0:D3}.db" -f $start)
    if (Test-Path -LiteralPath $wImg) { Remove-Item -LiteralPath $wImg -Recurse -Force }
    if (Test-Path -LiteralPath $wSparse) { Remove-Item -LiteralPath $wSparse -Recurse -Force }
    if (Test-Path -LiteralPath $wDb) { Remove-Item -LiteralPath $wDb -Force }
    New-Item -ItemType Directory -Force -Path $wImg, $wSparse | Out-Null
    foreach ($f in $slice) {
      Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $wImg $f.Name) -Force
    }
    Write-Host "[STEP] window start=$start count=$count"
    $code = Invoke-Colmap { & $Colmap feature_extractor --database_path $wDb --image_path $wImg --ImageReader.single_camera 0 --FeatureExtraction.use_gpu $gpuFlag }
    if ($code -ne 0 -and $gpuFlag -eq 1) {
      $code = Invoke-Colmap { & $Colmap feature_extractor --database_path $wDb --image_path $wImg --ImageReader.single_camera 0 --FeatureExtraction.use_gpu 0 }
    }
    if ($code -ne 0) { continue }
    $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $wDb --FeatureMatching.use_gpu $gpuFlag }
    if ($code -ne 0 -and $gpuFlag -eq 1) {
      $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $wDb --FeatureMatching.use_gpu 0 }
    }
    if ($code -ne 0) { continue }
    $code = Invoke-Colmap {
      & $Colmap mapper --database_path $wDb --image_path $wImg --output_path $wSparse `
        --Mapper.multiple_models 1 `
        --Mapper.init_min_tri_angle 2 `
        --Mapper.init_max_forward_motion 1 `
        --Mapper.init_min_num_inliers 15 `
        --Mapper.abs_pose_min_num_inliers 6 `
        --Mapper.abs_pose_min_inlier_ratio 0.08 `
        --Mapper.filter_min_tri_angle 0.4 `
        --Mapper.min_num_matches 5
    }
    if ($code -ne 0) { continue }
    $wp = Select-BestSparseModel -SparseRoot $wSparse
    $wn = [int]$wp.registered
    Write-Host "[STEP] window start=$start registered=$wn"
    if ($wn -gt $winBestReg -and $wp.path) {
      $winBestReg = $wn
      $keepSparse = Join-Path $winWork "best_sparse"
      $keepImages = Join-Path $winWork "best_images"
      if (Test-Path -LiteralPath $keepSparse) { Remove-Item -LiteralPath $keepSparse -Recurse -Force }
      if (Test-Path -LiteralPath $keepImages) { Remove-Item -LiteralPath $keepImages -Recurse -Force }
      Copy-Item -LiteralPath $wp.path -Destination $keepSparse -Recurse -Force
      # 必须先拷到 best_images：成功后会清空 imagesDir，不能再从原路径 Copy
      $kept = Copy-JpgFiles -FromDir $wImg -ToDir $keepImages
      if ($kept -lt 1) {
        Write-Host "[WARN] window best_images copy got 0 from $wImg"
      } else {
        Write-Host "[STEP] window keep_images=$kept -> $keepImages"
      }
      $winBestSparse = $keepSparse
      $winBestFiles = @($slice)
    }
    # 已经够用就提前停，省时间
    if ($winBestReg -ge [Math]::Min(36, $winSize - 2)) { break }
  }

  if ($winBestReg -ge $minRegHard -and $winBestSparse) {
    Write-Step "[STEP] window_salvage ok registered=$winBestReg" -Progress 52
    $keepImages = Join-Path $winWork "best_images"
    $keepCount = @(Get-ChildItem -LiteralPath $keepImages -Filter "*.jpg" -File -ErrorAction SilentlyContinue).Count
    if ($keepCount -lt 1) {
      Fail "分段抢救成功但 best_images 为空（$keepImages）。请更新 run_pipeline.ps1 后重试。"
    }
    Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    $restored = Copy-JpgFiles -FromDir $keepImages -ToDir $imagesDir
    $copiedBack = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue)
    if ($copiedBack.Count -lt 1 -or $restored -lt 1) {
      Fail "分段抢救后 images 目录为空（源=$keepImages keepCount=$keepCount restored=$restored）"
    }
    if (Test-Path -LiteralPath $sparseDir) { Remove-Item -LiteralPath $sparseDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $sparseDir | Out-Null
    $model0 = Join-Path $sparseDir "0"
    Copy-Item -LiteralPath $winBestSparse -Destination $model0 -Recurse -Force
    $bestReg = $winBestReg
    $copied = @($copiedBack | Sort-Object Name)
    $minReg = $minRegHard
    $partialSalvage = $true
    # 分段抢救已得到真实视觉位姿：必须清掉早期 ForcePoseFallback，否则后面会用假轨迹覆盖
    $script:ForcePoseFallback = $false
    Write-Host "[STEP] window_salvage restored images=$($copied.Count) from best_images (keep visual COLMAP, skip synthetic prior)"
  } else {
    Remove-Item -LiteralPath $winWork -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "[WARN] window salvage best=$winBestReg (<$minRegHard), try IMU pose prior only if no usable model"
    $model0 = $null
    $bestReg = [Math]::Max(0, $winBestReg)
  }
  Remove-Item -LiteralPath $winWork -Recurse -Force -ErrorAction SilentlyContinue
}

# 是否已有可用的视觉 SfM 模型（分段抢救成功也算）
$haveVisualModel = (
  -not [string]::IsNullOrWhiteSpace($model0) -and
  (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin")) -and
  ($bestReg -ge $minRegHard)
)
if ($haveVisualModel) {
  $script:ForcePoseFallback = $false
}

# 有 ≥硬门槛视觉位姿则继续 Brush；IMU/假轨迹仅作「完全没有视觉模型」时的退路
if ($haveVisualModel) {
  $minReg = $minRegHard
  if ($bestReg -lt [Math]::Max($minRegHard, [int][Math]::Ceiling($copied.Count * 0.50))) {
    $lowRegContinue = $true
    $partialSalvage = $true
    Write-Host "[WARN] low registration $bestReg/$($copied.Count) (<50%), continue Brush like OoOSplat"
  } else {
    Write-Host "[STEP] visual COLMAP ok registered=$bestReg/$($copied.Count) — will NOT overwrite with forced prior"
  }
}

# 仅当确实没有可用视觉模型时，才强制轨迹先验（有 IMU 用陀螺仪，否则匀速前向）
# 注意：不可再用 ForcePoseFallback 单独触发，否则会盖掉 window_salvage 的真位姿
$needForcedPrior = (-not $haveVisualModel)
if ($needForcedPrior -and -not $isPano) {
  Write-Step "[STEP] forced_pose_prior" -Progress 53
  Write-Status -Status "running" -Step "forced_pose_prior" -Message "视觉位姿不足，强制生成轨迹先验以保证出 3D…" -Progress 53 -Extra @{
    frameCount = $copied.Count
  }
  $copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
  if ($copied.Count -lt 3) {
    $framesAll = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File | Sort-Object Name)
    foreach ($f in $framesAll) {
      Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $imagesDir $f.Name) -Force -ErrorAction SilentlyContinue
    }
    $copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
  }
  $gyroCsv = ""; $tsCsv = ""
  if ($script:ImuMeta) {
    if ($script:ImuMeta.gyro) { $gyroCsv = [string]$script:ImuMeta.gyro }
    if ($script:ImuMeta.ts) { $tsCsv = [string]$script:ImuMeta.ts }
  }
  try {
    $imuRes = Invoke-ImuPosePriorFallback -ImagesDir $imagesDir -SparseDir $sparseDir -Database $db `
      -ColmapExe $Colmap -Video $VideoPath -GyroCsv $gyroCsv -TsCsv $tsCsv -GpuFlag $gpuFlag
  } catch {
    Write-Host "[WARN] forced prior exception: $($_.Exception.Message)"
    $imuRes = $null
  }
  if ($imuRes -and $imuRes.path -and (Test-Path -LiteralPath (Join-Path $imuRes.path "cameras.bin"))) {
    $model0 = $imuRes.path
    $bestReg = [int]$imuRes.registered
    if ($bestReg -lt 3) { $bestReg = [int]$imuRes.images }
    $minReg = 3
    $partialSalvage = $true
    $script:ImuPosePrior = $true
    Write-Step "[STEP] forced_pose_prior ok images=$($imuRes.images) registered=$bestReg" -Progress 54
    Write-Status -Status "running" -Step "forced_pose_prior" -Message "强制先验轨迹已生成（$bestReg 张，质量可能较低但保证有 3D）" -Progress 54 -Extra @{
      frameCount       = $copied.Count
      registeredImages = $bestReg
      imuPrior         = $true
      forcedPrior      = $true
    }
  } else {
    Write-Host "[WARN] forced prior converter failed; will try emergency PLY after Brush"
  }
}

# 仍无模型：最后再试一次强制先验（含全景也试）
if ([string]::IsNullOrWhiteSpace($model0) -or -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin"))) {
  Write-Host "[WARN] no COLMAP model — last forced prior attempt"
  $copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
  $gyroCsv = ""; $tsCsv = ""
  if ($script:ImuMeta) {
    if ($script:ImuMeta.gyro) { $gyroCsv = [string]$script:ImuMeta.gyro }
    if ($script:ImuMeta.ts) { $tsCsv = [string]$script:ImuMeta.ts }
  }
  try {
    $imuRes = Invoke-ImuPosePriorFallback -ImagesDir $imagesDir -SparseDir $sparseDir -Database $db `
      -ColmapExe $Colmap -Video $VideoPath -GyroCsv $gyroCsv -TsCsv $tsCsv -GpuFlag $gpuFlag
  } catch { $imuRes = $null }
  if ($imuRes -and $imuRes.path -and (Test-Path -LiteralPath (Join-Path $imuRes.path "cameras.bin"))) {
    $model0 = $imuRes.path
    $bestReg = [int]$imuRes.images
    $minReg = 3
    $partialSalvage = $true
    $script:ImuPosePrior = $true
  }
}
if ([string]::IsNullOrWhiteSpace($model0) -or -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin"))) {
  # 绝对不能空着手失败：后面用应急 PLY；先造空目录占位
  Write-Host "[WARN] still no pose model — emergency PLY path only"
  $script:EmergencyPlyOnly = $true
  $sparse0tmp = Join-Path $sparseDir "0"
  New-Item -ItemType Directory -Force -Path $sparse0tmp | Out-Null
  $model0 = $sparse0tmp
  $bestReg = $copied.Count
  $minReg = 0
  $partialSalvage = $true
} elseif ($bestReg -lt $minReg) {
  Write-Host "[WARN] registered $bestReg < minReg $minReg — continue anyway (must produce 3D)"
  $partialSalvage = $true
  $minReg = [Math]::Min($minReg, $bestReg)
}
if ($partialSalvage) {
  if ($script:ImuPosePrior) {
    Write-Host "[WARN] using IMU gyro pose prior (relative scale; quality depends on triangulation)"
  } else {
    Write-Host "[WARN] partial salvage: using $bestReg images from one time window (not full video)"
  }
}
# Brush 约定读 colmap/sparse/0
$sparse0 = Join-Path $sparseDir "0"
if ($model0 -ne $sparse0) {
  if (Test-Path -LiteralPath $sparse0) { Remove-Item -LiteralPath $sparse0 -Recurse -Force }
  Move-Item -LiteralPath $model0 -Destination $sparse0 -Force
}

$points3dCount = 0
try {
  $ptTxtDir = Join-Path $JobDir "_pts_count_txt"
  if (Test-Path -LiteralPath $ptTxtDir) { Remove-Item -LiteralPath $ptTxtDir -Recurse -Force -ErrorAction SilentlyContinue }
  New-Item -ItemType Directory -Force -Path $ptTxtDir | Out-Null
  & $Colmap model_converter --input_path $sparse0 --output_path $ptTxtDir --output_type TXT 2>$null | Out-Null
  $ptsFile = Join-Path $ptTxtDir "points3D.txt"
  if (Test-Path -LiteralPath $ptsFile) {
    $points3dCount = @(Get-Content -LiteralPath $ptsFile | Where-Object { $_ -and $_ -notmatch '^\s*#' -and $_ -match '^\d+' }).Count
  }
  Remove-Item -LiteralPath $ptTxtDir -Recurse -Force -ErrorAction SilentlyContinue
} catch {}

$readyMsg = if ($script:ImuPosePrior) {
  "COLMAP/IMU 先验完成（$bestReg/$($copied.Count)，相对尺度）"
} elseif ($partialSalvage -and $lowRegContinue) {
  "COLMAP 完成但注册偏低（$bestReg/$($copied.Count)，仍继续训练）"
} elseif ($partialSalvage) {
  "COLMAP 分段抢救成功（注册 $bestReg/$($copied.Count)，仅为视频局部）"
} else {
  "COLMAP 完成（注册 $bestReg/$($copied.Count)，$videoCount 段）"
}
Write-Status -Status "running" -Step "colmap_ready" -Message $readyMsg -Progress 55 -Extra @{
  frameCount       = $copied.Count
  registeredImages = $bestReg
  videoCount       = $videoCount
  quality          = $q
  points3d         = $points3dCount
  partialSalvage   = [bool]$partialSalvage
}
Write-Step "[STEP] colmap_ready registered=$bestReg/$($copied.Count) points3d=$points3dCount partial=$partialSalvage" -Progress 55

# ----- 2b) GPS 定尺（多段且坐标相距足够远时） -----
$metricScale = 1.0
$metricScaled = $false
$colmapMetricApplied = $false
$metricNote = "未定尺（需至少两段带 GPS 且直线距离≥8m 的视频）"

function Get-HaversineMeters([double]$lat1, [double]$lng1, [double]$lat2, [double]$lng2) {
  $r = 6371000.0
  $p1 = $lat1 * [Math]::PI / 180.0
  $p2 = $lat2 * [Math]::PI / 180.0
  $dp = ($lat2 - $lat1) * [Math]::PI / 180.0
  $dl = ($lng2 - $lng1) * [Math]::PI / 180.0
  $a = [Math]::Sin($dp / 2.0) * [Math]::Sin($dp / 2.0) +
       [Math]::Cos($p1) * [Math]::Cos($p2) * [Math]::Sin($dl / 2.0) * [Math]::Sin($dl / 2.0)
  return 2.0 * $r * [Math]::Atan2([Math]::Sqrt($a), [Math]::Sqrt(1.0 - $a))
}

function Convert-ColmapQuatToR([double]$qw, [double]$qx, [double]$qy, [double]$qz) {
  # COLMAP: world-to-camera rotation; R rows
  $R = @(
    @(1 - 2*($qy*$qy + $qz*$qz), 2*($qx*$qy - $qz*$qw), 2*($qx*$qz + $qy*$qw)),
    @(2*($qx*$qy + $qz*$qw), 1 - 2*($qx*$qx + $qz*$qz), 2*($qy*$qz - $qx*$qw)),
    @(2*($qx*$qz - $qy*$qw), 2*($qy*$qz + $qx*$qw), 1 - 2*($qx*$qx + $qy*$qy))
  )
  return $R
}

function Get-CameraCenterFromColmapLine([string]$line) {
  # IMAGE_ID QW QX QY QZ TX TY TZ CAMERA_ID NAME
  $p = $line.Trim() -split '\s+'
  if ($p.Count -lt 10) { return $null }
  $qw = [double]$p[1]; $qx = [double]$p[2]; $qy = [double]$p[3]; $qz = [double]$p[4]
  $tx = [double]$p[5]; $ty = [double]$p[6]; $tz = [double]$p[7]
  $name = $p[9]
  $R = Convert-ColmapQuatToR $qw $qx $qy $qz
  # C = -R^T * t
  $cx = -($R[0][0]*$tx + $R[1][0]*$ty + $R[2][0]*$tz)
  $cy = -($R[0][1]*$tx + $R[1][1]*$ty + $R[2][1]*$tz)
  $cz = -($R[0][2]*$tx + $R[1][2]*$ty + $R[2][2]*$tz)
  return @{ x = $cx; y = $cy; z = $cz; name = $name }
}

function Get-FfprobeGps([string]$Path) {
  try {
    $tag = & $Ffprobe -v error -show_entries format_tags=location:format_tags=location-eng -of default=nw=1:nk=1 $Path 2>$null |
      Select-Object -First 1
    if (-not $tag) { return $null }
    $s = $tag.ToString().Trim()
    # +31.2304+121.4737/  or similar
    if ($s -match '([+-]?\d+(\.\d+)?)[+/,\s]+([+-]?\d+(\.\d+)?)') {
      return @{ lat = [double]$Matches[1]; lng = [double]$Matches[3] }
    }
  } catch {}
  return $null
}

try {
  $metaPath = Join-Path $JobDir "videos_meta.json"
  $segGps = @{}
  if (Test-Path -LiteralPath $metaPath) {
    $meta = Get-Content -LiteralPath $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($v in @($meta.videos)) {
      $idx = [int]$v.index
      $lat = $null; $lng = $null
      if ($null -ne $v.lat -and $null -ne $v.lng -and "$($v.lat)" -ne '' -and "$($v.lng)" -ne '') {
        $lat = [double]$v.lat; $lng = [double]$v.lng
      } elseif ($v.path) {
        $g = Get-FfprobeGps -Path ([string]$v.path)
        if ($g) { $lat = $g.lat; $lng = $g.lng }
      }
      if ($null -ne $lat -and $null -ne $lng -and [Math]::Abs($lat) -le 90 -and [Math]::Abs($lng) -le 180) {
        if (-not ($lat -eq 0 -and $lng -eq 0)) {
          $segGps[$idx] = @{ lat = $lat; lng = $lng }
        }
      }
    }
  }
  # 主视频无 meta 时再试 ffprobe
  if (-not $segGps.ContainsKey(0)) {
    $g0 = Get-FfprobeGps -Path $VideoPath
    if ($g0) { $segGps[0] = $g0 }
  }

  if ($segGps.Count -ge 2) {
    Write-Status -Status "running" -Step "gps_scale" -Message "正在根据 GPS 估计米制尺度…" -Progress 58
    $txtDir = Join-Path $JobDir "_gps_model_txt"
    if (Test-Path -LiteralPath $txtDir) { Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $txtDir | Out-Null
    & $Colmap model_converter --input_path $sparse0 --output_path $txtDir --output_type TXT 2>$null | Out-Null
    $imgTxt = Join-Path $txtDir "images.txt"
    $centers = @{}
    if (Test-Path -LiteralPath $imgTxt) {
      Get-Content -LiteralPath $imgTxt | ForEach-Object {
        $line = $_
        if (-not $line -or $line -match '^\s*#' -or $line -notmatch '\.(jpg|jpeg|png|JPG|JPEG|PNG)\s*$') { return }
        $c = Get-CameraCenterFromColmapLine $line
        if (-not $c) { return }
        if ($c.name -match '^v(\d{2})_') {
          $si = [int]$Matches[1]
          if (-not $centers.ContainsKey($si)) { $centers[$si] = New-Object System.Collections.Generic.List[object] }
          [void]$centers[$si].Add($c)
        } elseif ($videoCount -eq 1) {
          if (-not $centers.ContainsKey(0)) { $centers[0] = New-Object System.Collections.Generic.List[object] }
          [void]$centers[0].Add($c)
        }
      }
    }

    function Get-MeanCenter($list) {
      if (-not $list -or $list.Count -eq 0) { return $null }
      $sx = 0.0; $sy = 0.0; $sz = 0.0
      foreach ($c in $list) { $sx += $c.x; $sy += $c.y; $sz += $c.z }
      $n = [double]$list.Count
      return @{ x = $sx / $n; y = $sy / $n; z = $sz / $n }
    }

    $scales = New-Object System.Collections.Generic.List[double]
    $keys = @($segGps.Keys | Sort-Object)
    for ($i = 0; $i -lt $keys.Count; $i++) {
      for ($j = $i + 1; $j -lt $keys.Count; $j++) {
        $a = $keys[$i]; $b = $keys[$j]
        if (-not $centers.ContainsKey($a) -or -not $centers.ContainsKey($b)) { continue }
        $ca = Get-MeanCenter $centers[$a]
        $cb = Get-MeanCenter $centers[$b]
        if (-not $ca -or -not $cb) { continue }
        $dx = $ca.x - $cb.x; $dy = $ca.y - $cb.y; $dz = $ca.z - $cb.z
        $colmapDist = [Math]::Sqrt($dx*$dx + $dy*$dy + $dz*$dz)
        if ($colmapDist -lt 1e-4) { continue }
        $gpsDist = Get-HaversineMeters $segGps[$a].lat $segGps[$a].lng $segGps[$b].lat $segGps[$b].lng
        if ($gpsDist -lt 8.0) { continue }
        $s = $gpsDist / $colmapDist
        if ($s -gt 0.05 -and $s -lt 5000) { [void]$scales.Add($s) }
      }
    }

    if ($scales.Count -gt 0) {
      $sorted = $scales | Sort-Object
      $metricScale = [double]$sorted[[int][Math]::Floor(($sorted.Count - 1) / 2)]
      $metricScaled = $true
      $metricNote = ("GPS 定尺 ×{0:N4}（{1} 对基线）" -f $metricScale, $scales.Count)
      Write-Host "[STEP] gps_scale scale=$metricScale pairs=$($scales.Count)"

      # COLMAP model_transformer 常用 3×4 仿射矩阵（纯尺度）
      $sInv = $metricScale.ToString([System.Globalization.CultureInfo]::InvariantCulture)
      $tf = Join-Path $JobDir "gps_scale_transform.txt"
      @"
$sInv 0 0 0
0 $sInv 0 0
0 0 $sInv 0
"@ | Set-Content -LiteralPath $tf -Encoding ASCII

      $scaledSparse = Join-Path $sparseDir "0_metric"
      if (Test-Path -LiteralPath $scaledSparse) { Remove-Item -LiteralPath $scaledSparse -Recurse -Force }
      New-Item -ItemType Directory -Force -Path $scaledSparse | Out-Null
      & $Colmap model_transformer --input_path $sparse0 --output_path $scaledSparse --transform_path $tf
      if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $scaledSparse "cameras.bin"))) {
        Remove-Item -LiteralPath $sparse0 -Recurse -Force -ErrorAction SilentlyContinue
        Move-Item -LiteralPath $scaledSparse -Destination $sparse0 -Force
        $colmapMetricApplied = $true
        Write-Host "[STEP] gps_scale applied to COLMAP model"
      } else {
        # 部分 COLMAP 版本要 4×4，再试一次
        @"
$sInv 0 0 0
0 $sInv 0 0
0 0 $sInv 0
0 0 0 1
"@ | Set-Content -LiteralPath $tf -Encoding ASCII
        if (Test-Path -LiteralPath $scaledSparse) { Remove-Item -LiteralPath $scaledSparse -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $scaledSparse | Out-Null
        & $Colmap model_transformer --input_path $sparse0 --output_path $scaledSparse --transform_path $tf
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $scaledSparse "cameras.bin"))) {
          Remove-Item -LiteralPath $sparse0 -Recurse -Force -ErrorAction SilentlyContinue
          Move-Item -LiteralPath $scaledSparse -Destination $sparse0 -Force
          $colmapMetricApplied = $true
          Write-Host "[STEP] gps_scale applied to COLMAP model (4x4)"
        } else {
          Write-Host "[WARN] model_transformer 失败，Brush 将在未定尺模型上训练；稍后尝试缩放 PLY"
        }
      }
      "scale=$metricScale`npairs=$($scales.Count)`napplied=$colmapMetricApplied`nnote=$metricNote" |
        Set-Content -LiteralPath (Join-Path $JobDir "gps_scale.txt") -Encoding UTF8
    } else {
      $metricScaled = $false
      $metricNote = "GPS 点过近或与轨迹对不齐，未定尺（需两段≥8m 间距）"
      Write-Host "[STEP] gps_scale skip: $metricNote"
    }
    Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue
  } else {
    Write-Host "[STEP] gps_scale skip: 有效 GPS 段数=$($segGps.Count)"
  }
} catch {
  Write-Host "[WARN] gps_scale failed: $($_.Exception.Message)"
  $metricScaled = $false
  $metricNote = "GPS 定尺出错，已跳过"
}

Write-Status -Status "running" -Step "gps_scale" -Message $metricNote -Progress 58 -Extra @{
  metricScaled = $metricScaled
  metricScale  = $metricScale
  quality      = $q
  videoCount   = $videoCount
}

# ----- 3) Brush（优先 OOOBrush + 可选 MoGe-2 深度/法线辅助） -----
$script:GeometryAssistUsed = $false
$script:OooBrush = $false
$oooBrushCandidate = Join-Path $OooSplatRoot "engines/brush/brush_app.exe"
if ((Test-Path -LiteralPath $oooBrushCandidate)) {
  # OOOBrush 带 geometry-supervision；普通 Brush 0.3 没有
  $Brush = $oooBrushCandidate
  $script:OooBrush = $true
  Write-Host "[STEP] prefer OOOBrush: $Brush"
}
if ([string]::IsNullOrWhiteSpace($Brush) -or -not (Test-Path -LiteralPath $Brush)) {
  Write-Host "[WARN] Brush CLI missing — emergency PLY only"
  $script:EmergencyPlyOnly = $true
}

# 深度与法线辅助（对齐 OoOSplat「深度与法线辅助」）：视觉位姿可用时跑 MoGe-2
$mogeWorker = Join-Path $OooSplatRoot "engines/inference/bundle/runtime/ooo-splat-inference-webgpu.exe"
$mogeScript = Join-Path $PSScriptRoot "moge_geometry_assist.py"
$canMoge = ($GeometryAssist -ne 0) -and (-not $script:EmergencyPlyOnly) -and (-not $script:ImuPosePrior) -and
  (Test-Path -LiteralPath $mogeWorker) -and (Test-Path -LiteralPath $mogeScript) -and
  (Test-Path -LiteralPath (Join-Path $sparse0 "cameras.bin")) -and (-not $isPano)
if ($canMoge) {
  $mogeMax = switch ($q) {
    "fast" { 64 }
    "fine" { 800 }
    default { 240 }
  }
  Write-Step "[STEP] moge_geometry_assist maxViews=$mogeMax" -Progress 58
  Write-Status -Status "running" -Step "moge_assist" -Message "深度与法线辅助（MoGe-2）推理中…" -Progress 58 -Extra @{
    frameCount = $copied.Count
    quality    = $q
  }
  $pyExe = $null
  $pyPrefix = @()
  if (Get-Command python -ErrorAction SilentlyContinue) { $pyExe = "python" }
  elseif (Get-Command py -ErrorAction SilentlyContinue) { $pyExe = "py"; $pyPrefix = @("-3") }
  elseif (Get-Command python3 -ErrorAction SilentlyContinue) { $pyExe = "python3" }
  if ($null -eq $pyExe) {
    Write-Host "[WARN] python not found — skip MoGe assist"
  } else {
    $mogeArgs = $pyPrefix + @(
      $mogeScript,
      "--dataset", $colmapDir,
      "--ooo-root", $OooSplatRoot,
      "--colmap", $Colmap,
      "--max-views", "$mogeMax"
    )
    try {
      & $pyExe @mogeArgs 2>&1 | Tee-Object -FilePath (Join-Path $JobDir "moge_assist.log") | Out-Host
      $mogeCode = $LASTEXITCODE
      $logTail = @(Get-Content -LiteralPath (Join-Path $JobDir "moge_assist.log") -Tail 8 -ErrorAction SilentlyContinue)
      $okLine = $logTail | Where-Object { $_ -match '"ok"\s*:\s*true' } | Select-Object -Last 1
      if ($mogeCode -eq 0 -and $okLine) {
        $script:GeometryAssistUsed = $true
        Write-Host "[STEP] moge_assist ok: $okLine"
        Write-Status -Status "running" -Step "moge_assist" -Message "深度与法线图已就绪，将启用几何监督训练" -Progress 60
      } else {
        Write-Host "[WARN] moge_assist failed exit=$mogeCode — continue without depth maps"
      }
    } catch {
      Write-Host "[WARN] moge_assist exception: $($_.Exception.Message)"
    }
  }
} elseif ($GeometryAssist -ne 0 -and $script:ImuPosePrior) {
  Write-Host "[WARN] skip MoGe assist on forced/IMU pose prior (maps would mislead)"
}

# OOOBrush：有深度图则开 orientation；始终尝试 depth-distortion（无需 MoGe）
$script:GeometryBrushArgs = @()
if ($script:OooBrush -and -not $script:EmergencyPlyOnly) {
  $hasDepthMaps = (Test-Path -LiteralPath (Join-Path $colmapDir "depths")) -and
    (@(Get-ChildItem -LiteralPath (Join-Path $colmapDir "depths") -Filter "*.png" -Recurse -ErrorAction SilentlyContinue).Count -ge 3)
  if ($hasDepthMaps) {
    $script:GeometryBrushArgs = @(
      "--geometry-supervision", "on",
      "--geometry-orientation", "true",
      "--geometry-free-space", "false",
      "--geometry-depth-distortion", "true"
    )
    Write-Host "[STEP] geometry supervision: orientation+depth-distortion (MoGe maps)"
  } else {
    # Off 会关掉全部；要用 on + 只开 depth-distortion
    $script:GeometryBrushArgs = @(
      "--geometry-supervision", "on",
      "--geometry-orientation", "false",
      "--geometry-free-space", "false",
      "--geometry-depth-distortion", "true"
    )
    Write-Host "[STEP] geometry supervision: depth-distortion only (no MoGe maps)"
  }
}

$brushHint = if ($gpu.hasNvidia) { "Brush 训练中（$($gpu.name), $($gpu.vramMb)MB, $q）" } else { "Brush 训练中（无独显，会较慢）" }
Write-Status -Status "running" -Step "brush_train" -Message $brushHint -Progress 62 -Extra @{
  frameCount = $frames.Count
  tier       = $profile.tier
  quality    = $q
}
Write-Step "[STEP] brush_train" -Progress 62

$exportName = "point_cloud.ply"
# IMU 先验轨迹：降分辨率/抽帧，避免 Brush 因包围盒或显存直接崩
if ($script:ImuPosePrior) {
  $MaxSplats = [Math]::Min($MaxSplats, 400000)
  $TotalSteps = [Math]::Min($TotalSteps, 8000)
  $MaxResolution = [Math]::Min($MaxResolution, 720)
  Write-Host "[STEP] IMU prior brush caps: splats=$MaxSplats steps=$TotalSteps res=$MaxResolution"
}

function Invoke-BrushOnce {
  param(
    [int]$Splats,
    [int]$Steps,
    [int]$Res,
    [int]$Subsample = 1,
    [int]$MaxFrames = 0
  )
  if (Test-Path -LiteralPath $exportDir) {
    Get-ChildItem -LiteralPath $exportDir -Filter "*.ply" -ErrorAction SilentlyContinue |
      Remove-Item -Force -ErrorAction SilentlyContinue
  } else {
    New-Item -ItemType Directory -Force -Path $exportDir | Out-Null
  }
  $brushArgs = @(
    $colmapDir,
    "--total-steps", "$Steps",
    "--max-splats", "$Splats",
    "--max-resolution", "$Res",
    "--export-every", "$Steps",
    "--export-path", $exportDir,
    "--export-name", $exportName
  )
  if ($Subsample -gt 1) {
    $brushArgs += @("--subsample-frames", "$Subsample")
  }
  if ($MaxFrames -gt 0) {
    $brushArgs += @("--max-frames", "$MaxFrames")
  }
  if ($script:GeometryBrushArgs -and $script:GeometryBrushArgs.Count -gt 0) {
    $brushArgs += $script:GeometryBrushArgs
  }
  if (-not [string]::IsNullOrWhiteSpace($BrushExtraArgs)) {
    $brushArgs += ($BrushExtraArgs -split '\s+' | Where-Object { $_ -ne "" })
  }
  $errLog = Join-Path $JobDir "brush_stderr.log"
  $outLog = Join-Path $JobDir "brush_stdout.log"
  Write-Step "[STEP] brush cmdline: $Brush $($brushArgs -join ' ')" -Progress 65
  # 用 cmd 捕获，避免 PWSH 把 panic stderr 当成终止错误；关键行回写 job.log
  $argLine = ($brushArgs | ForEach-Object {
    $s = "$_"
    if ($s -match '[\s"]') { '"' + ($s -replace '"', '\"') + '"' } else { $s }
  }) -join ' '
  $cmdLine = "`"$Brush`" $argLine"
  cmd /c "$cmdLine > `"$outLog`" 2> `"$errLog`""
  $code = $LASTEXITCODE
  foreach ($logf in @($outLog, $errLog)) {
    if (-not (Test-Path -LiteralPath $logf)) { continue }
    $tail = @(Get-Content -LiteralPath $logf -Tail 40 -ErrorAction SilentlyContinue)
    foreach ($el in $tail) {
      if ($el -and ($el -match 'panic|error|Error|Need at least|min > max|NaN|step|Export|export|Training|Loaded|views')) {
        Write-Host "[BRUSH] $el"
      }
    }
  }
  return $code
}

function Export-EmergencyGaussianPly {
  param(
    [string]$OutPath,
    [string]$SparseModel,
    [string]$ImagesDir
  )
  # 从 COLMAP points3D 或沿轨迹合成点，写出最小可用 3DGS ASCII PLY（保证任务成功）
  $pts = New-Object System.Collections.Generic.List[object]
  $txtDir = Join-Path $JobDir "_emergency_txt"
  if (-not [string]::IsNullOrWhiteSpace($SparseModel) -and (Test-Path -LiteralPath (Join-Path $SparseModel "cameras.bin"))) {
    try {
      if (Test-Path -LiteralPath $txtDir) { Remove-Item -LiteralPath $txtDir -Recurse -Force }
      New-Item -ItemType Directory -Force -Path $txtDir | Out-Null
      & $Colmap model_converter --input_path $SparseModel --output_path $txtDir --output_type TXT 2>$null
      $p3 = Join-Path $txtDir "points3D.txt"
      if (Test-Path -LiteralPath $p3) {
        Get-Content -LiteralPath $p3 | ForEach-Object {
          $ln = $_.Trim()
          if ($ln.Length -lt 5 -or $ln.StartsWith("#")) { return }
          $p = $ln -split "\s+"
          if ($p.Count -ge 7) {
            [void]$pts.Add([pscustomobject]@{
              x = [double]$p[1]; y = [double]$p[2]; z = [double]$p[3]
              r = [int]$p[4]; g = [int]$p[5]; b = [int]$p[6]
            })
          }
        }
      }
    } catch {
      Write-Host "[WARN] emergency read points3D: $($_.Exception.Message)"
    }
  }
  if ($pts.Count -lt 8) {
    $imgs = @(Get-ChildItem -LiteralPath $ImagesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | Sort-Object Name)
    $n = [Math]::Max(24, [Math]::Min(400, [Math]::Max(8, $imgs.Count * 3)))
    for ($i = 0; $i -lt $n; $i++) {
      $t = if ($n -le 1) { 0.0 } else { $i / ($n - 1.0) }
      $ang = $t * 6.28318530718
      $rad = 0.35 + 0.15 * [Math]::Sin($ang * 2)
      [void]$pts.Add([pscustomobject]@{
        x = [Math]::Cos($ang) * $rad
        y = 0.05 * [Math]::Sin($ang * 3)
        z = $t * 2.0 + [Math]::Sin($ang) * $rad * 0.3
        r = 160; g = 170; b = 180
      })
    }
    Write-Host "[WARN] emergency PLY: synthetic cloud points=$($pts.Count)"
  } else {
    Write-Host "[STEP] emergency PLY: from COLMAP points=$($pts.Count)"
  }
  # 下采样上限，避免超大文件
  if ($pts.Count -gt 80000) {
    $stride = [Math]::Ceiling($pts.Count / 80000.0)
    $slim = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $pts.Count; $i += $stride) { [void]$slim.Add($pts[$i]) }
    $pts = $slim
  }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine("ply")
  [void]$sb.AppendLine("format ascii 1.0")
  [void]$sb.AppendLine("element vertex $($pts.Count)")
  foreach ($prop in @(
    "property float x","property float y","property float z",
    "property float nx","property float ny","property float nz",
    "property float f_dc_0","property float f_dc_1","property float f_dc_2",
    "property float opacity",
    "property float scale_0","property float scale_1","property float scale_2",
    "property float rot_0","property float rot_1","property float rot_2","property float rot_3"
  )) { [void]$sb.AppendLine($prop) }
  [void]$sb.AppendLine("end_header")
  # SH0 ≈ (color/255 - 0.5) / 0.28209479177387814
  $shc = 0.28209479177387814
  $logScale = [Math]::Log(0.02)
  foreach ($pt in $pts) {
    $fd0 = ((([double]$pt.r / 255.0) - 0.5) / $shc).ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $fd1 = ((([double]$pt.g / 255.0) - 0.5) / $shc).ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $fd2 = ((([double]$pt.b / 255.0) - 0.5) / $shc).ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $x = $pt.x.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $y = $pt.y.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $z = $pt.z.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $ls = $logScale.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    [void]$sb.AppendLine("$x $y $z 0 0 0 $fd0 $fd1 $fd2 0 $ls $ls $ls 1 0 0 0")
  }
  [System.IO.File]::WriteAllText($OutPath, $sb.ToString(), [System.Text.Encoding]::ASCII)
  return $OutPath
}

function Find-BrushPly {
  $p = Join-Path $exportDir $exportName
  if ((Test-Path -LiteralPath $p) -and ((Get-Item -LiteralPath $p).Length -gt 0)) { return $p }
  $candidates = @(Get-ChildItem -LiteralPath $exportDir -Filter "*.ply" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  if ($candidates.Count -gt 0 -and $candidates[0].Length -gt 0) {
    Copy-Item -LiteralPath $candidates[0].FullName -Destination $p -Force
    return $p
  }
  return $null
}

$trySplats = $MaxSplats
$trySteps = $TotalSteps
$tryRes = $MaxResolution
$trySub = if ($script:ImuPosePrior -and $copied.Count -gt 72) { 2 } else { 1 }
# 密抽帧时限制 Brush 视口，避免 OOM；视觉路径也设上限
$tryMaxFrames = 0
if ($script:ImuPosePrior) { $tryMaxFrames = 96 }
elseif ($copied.Count -gt 1600) { $tryMaxFrames = 1200; $trySub = [Math]::Max($trySub, 2) }
elseif ($copied.Count -gt 900) { $tryMaxFrames = 900 }

# 低显存：限制同时进 Brush 的视角数，用显存换「分辨率+训练步数」
$qfBrush = $false
if ($profile.ContainsKey("qualityFirstBrush")) { $qfBrush = [bool]$profile.qualityFirstBrush }
if ($qfBrush -and $profile.ContainsKey("brushMaxFramesCap")) {
  $cap = [int]$profile.brushMaxFramesCap
  if ($cap -gt 0) {
    if ($tryMaxFrames -le 0 -or $tryMaxFrames -gt $cap) { $tryMaxFrames = $cap }
    Write-Host "[STEP] quality-first max-frames cap=$tryMaxFrames (keep res/steps, fit 4GB VRAM)"
  }
}

$ply = $null
$brushCode = -1
$hasCamBin = (Test-Path -LiteralPath (Join-Path $sparse0 "cameras.bin"))
if ($script:EmergencyPlyOnly -or -not $hasCamBin) {
  Write-Host "[WARN] skip Brush (no cameras.bin) — emergency PLY"
  Write-Status -Status "running" -Step "emergency_ply" -Message "无可用位姿模型，导出应急 3D 点云…" -Progress 70
  New-Item -ItemType Directory -Force -Path $exportDir | Out-Null
  $ply = Export-EmergencyGaussianPly -OutPath (Join-Path $exportDir $exportName) -SparseModel $sparse0 -ImagesDir $imagesDir
  $script:EmergencyPly = $true
} else {
$boost = 1
if ($profile.ContainsKey("brushRetryBoost")) { $boost = [int]$profile.brushRetryBoost }
if ($boost -lt 1) { $boost = 1 }
Write-Host "[STEP] brush quality-first=$qfBrush tier=$($profile.tier) splats=$trySplats steps=$trySteps res=$tryRes framesCap=$tryMaxFrames retryBoost=$boost"
Write-Status -Status "running" -Step "brush_train" -Message ("质量优先训练中（{0}，{1} 点 / {2} 步 / {3}px，可能较慢）" -f $profile.tier, $trySplats, $trySteps, $tryRes) -Progress 65
$brushCode = Invoke-BrushOnce -Splats $trySplats -Steps $trySteps -Res $tryRes -Subsample $trySub -MaxFrames $tryMaxFrames
$ply = Find-BrushPly
$retriesLeft = [Math]::Max([Math]::Max(0, $BrushRetry), $boost)
if ($script:ImuPosePrior) { $retriesLeft = [Math]::Max($retriesLeft, 2) }
$retryRound = 0
while (($null -eq $ply) -and $retriesLeft -gt 0) {
  $retriesLeft--
  $retryRound++
  if ($qfBrush) {
    # 保质量重试：优先减点数；步数略增补偿；分辨率尽量不动；很晚才降分辨率
    $trySplats = [Math]::Max(120000, [int][Math]::Round($trySplats * 0.78))
    $trySteps = [Math]::Min(40000, [int][Math]::Round($trySteps * 1.08))
    if ($retryRound -ge 5) {
      $tryRes = [Math]::Max(720, [int][Math]::Round($tryRes * 0.92))
    }
    if ($retryRound -ge 7) {
      $tryRes = [Math]::Max(640, [int][Math]::Round($tryRes * 0.9))
      if ($tryMaxFrames -gt 0) { $tryMaxFrames = [Math]::Max(48, [int][Math]::Round($tryMaxFrames * 0.85)) }
    }
    # 不提高 subsample：抽稀视角会明显糊
  } else {
    $trySplats = [Math]::Max(30000, [int][Math]::Round($trySplats * 0.5))
    $trySteps = [Math]::Max(2000, [int][Math]::Round($trySteps * 0.65))
    $tryRes = [Math]::Max(400, [int][Math]::Round($tryRes * 0.8))
    $trySub = [Math]::Max($trySub, 2)
    if ($script:ImuPosePrior) { $tryMaxFrames = [Math]::Max(24, [int][Math]::Round($tryMaxFrames * 0.75)) }
  }
  Write-Step "[STEP] brush retry#$retryRound splats=$trySplats steps=$trySteps res=$tryRes sub=$trySub maxFrames=$tryMaxFrames qf=$qfBrush" -Progress 70
  Write-Status -Status "running" -Step "brush_retry" -Message ("Brush 显存不足，保质量降点重试 #{0}（{1} 点 / {2} 步 / {3}px）…" -f $retryRound, $trySplats, $trySteps, $tryRes) -Progress 70 -Extra @{
    maxSplats = $trySplats
    quality   = $q
  }
  $brushCode = Invoke-BrushOnce -Splats $trySplats -Steps $trySteps -Res $tryRes -Subsample $trySub -MaxFrames $tryMaxFrames
  $ply = Find-BrushPly
}
} # end else (has cameras.bin)

if ($null -eq $ply) {
  # 有合法 COLMAP 时，应急点云观感极差；低显存档再做一轮「保底可训」参数，避免直接糊成应急点
  if ($qfBrush -and $hasCamBin -and -not $script:EmergencyPlyOnly) {
    $lastSplats = 180000
    $lastSteps = 20000
    $lastRes = 720
    $lastFrames = 64
    Write-Host "[STEP] brush last-chance quality floor splats=$lastSplats steps=$lastSteps res=$lastRes frames=$lastFrames"
    Write-Status -Status "running" -Step "brush_retry" -Message "最后一轮保质量训练（18 万点 / 2 万步 / 720px）…" -Progress 78
    $brushCode = Invoke-BrushOnce -Splats $lastSplats -Steps $lastSteps -Res $lastRes -Subsample 1 -MaxFrames $lastFrames
    $ply = Find-BrushPly
  }
}

if ($null -eq $ply) {
  Write-Host "[WARN] Brush failed exit=$brushCode — exporting emergency PLY (must produce 3D)"
  Write-Status -Status "running" -Step "emergency_ply" -Message "Brush 仍失败，只能导出应急点云（观感会很差；请关其它占显存程序后用「精细」重试）…" -Progress 88
  $emerge = Join-Path $exportDir $exportName
  New-Item -ItemType Directory -Force -Path $exportDir | Out-Null
  try {
    $ply = Export-EmergencyGaussianPly -OutPath $emerge -SparseModel $sparse0 -ImagesDir $imagesDir
  } catch {
    Write-Host "[WARN] emergency export: $($_.Exception.Message)"
    $ply = $null
  }
  if ($null -eq $ply -or -not (Test-Path -LiteralPath $ply) -or ((Get-Item -LiteralPath $ply).Length -lt 64)) {
    # 最后一搏：极简 8 点
    $fallback = Join-Path $JobDir "point_cloud.ply"
    Export-EmergencyGaussianPly -OutPath $fallback -SparseModel "" -ImagesDir $imagesDir | Out-Null
    $ply = $fallback
  }
  $script:EmergencyPly = $true
  $partialSalvage = $true
}

# COLMAP 已定尺则 Brush 输出已是米制；仅在 transform 失败时对 ASCII PLY 补乘（避免二次缩放）
$plyMetricApplied = $false
if ($metricScaled -and -not $colmapMetricApplied -and $metricScale -gt 0 -and [Math]::Abs($metricScale - 1.0) -gt 1e-6) {
  try {
    $raw = [System.IO.File]::ReadAllBytes($ply)
    $textProbe = [System.Text.Encoding]::ASCII.GetString($raw, 0, [Math]::Min(400, $raw.Length))
    if ($textProbe -match 'format ascii') {
      Write-Host "[STEP] scale ascii ply ×$metricScale"
      $lines = Get-Content -LiteralPath $ply
      $out = New-Object System.Collections.Generic.List[string]
      $inHeader = $true
      $propNames = New-Object System.Collections.Generic.List[string]
      foreach ($ln in $lines) {
        if ($inHeader) {
          [void]$out.Add($ln)
          if ($ln -match '^property\s+\S+\s+(\S+)') { [void]$propNames.Add($Matches[1]) }
          if ($ln -match '^end_header') { $inHeader = $false }
          continue
        }
        $parts = $ln.Trim() -split '\s+'
        if ($parts.Count -ge 3 -and $propNames.Count -ge 3) {
          for ($pi = 0; $pi -lt [Math]::Min($parts.Count, $propNames.Count); $pi++) {
            $pn = $propNames[$pi]
            if ($pn -eq 'x' -or $pn -eq 'y' -or $pn -eq 'z') {
              $parts[$pi] = ([double]$parts[$pi] * $metricScale).ToString([System.Globalization.CultureInfo]::InvariantCulture)
            } elseif ($pn -match '^scale_[012]$') {
              # 3DGS 存的是 log-scale
              $parts[$pi] = ([double]$parts[$pi] + [Math]::Log($metricScale)).ToString([System.Globalization.CultureInfo]::InvariantCulture)
            }
          }
          [void]$out.Add(($parts -join ' '))
        } else {
          [void]$out.Add($ln)
        }
      }
      $out | Set-Content -LiteralPath $ply -Encoding ASCII
      $plyMetricApplied = $true
    } else {
      Write-Host "[WARN] PLY 为二进制且 COLMAP 定尺未写入，步行米制可能不准"
      $metricNote = "已估尺度 ×$([string]::Format('{0:N4}', $metricScale))，但未能写入模型（二进制 PLY）"
      $metricScaled = $false
    }
  } catch {
    Write-Host "[WARN] ply scale skip: $($_.Exception.Message)"
    $metricScaled = $false
    $metricNote = "GPS 尺度估算成功但应用失败"
  }
} elseif ($colmapMetricApplied) {
  $plyMetricApplied = $true
}

if ($metricScaled -and -not $colmapMetricApplied -and -not $plyMetricApplied) {
  $metricScaled = $false
}

$doneMsg = "重建完成（$($profile.tier)/$q$(if($isPano){'/pano'} else {''})）"; if ($script:EmergencyPly) { $doneMsg = "已生成 3D（应急点云，质量有限；$($profile.tier)/$q）" } elseif ($script:ImuPosePrior) { $doneMsg = "已生成 3D（强制先验位姿；$($profile.tier)/$q）" } elseif ($script:GeometryAssistUsed) { $doneMsg = "重建完成（$($profile.tier)/$q · 深度与法线辅助）" }
if ($metricScaled) { $doneMsg = "$doneMsg · 已 GPS 定尺" }

$splatCount = 0
$plyBytes = 0
try {
  if (Test-Path -LiteralPath $ply) {
    $plyBytes = (Get-Item -LiteralPath $ply).Length
    $hdr = Get-Content -LiteralPath $ply -TotalCount 40 -ErrorAction SilentlyContinue
    foreach ($hl in @($hdr)) {
      if ($hl -match 'element\s+vertex\s+(\d+)') {
        $splatCount = [int64]$Matches[1]
        break
      }
    }
  }
} catch {}

Write-Status -Status "ready" -Step "done" -Message $doneMsg -Progress 100 -Extra @{
  frameCount       = $copied.Count
  ply              = "point_cloud.ply"
  tier             = $profile.tier
  quality          = $q
  pano             = $isPano
  gpuName          = $gpu.name
  maxSplats        = $trySplats
  metricScaled     = $metricScaled
  metricScale      = $metricScale
  metricNote       = $metricNote
  videoCount       = $videoCount
  registeredImages = $bestReg
  points3d         = $points3dCount
  splatCount       = $splatCount
  plyBytes         = $plyBytes
}
Write-Step "[STEP] done ply=$ply tier=$($profile.tier) quality=$q metricScaled=$metricScaled" -Progress 100
# 成功：保留 PLY + status.json + job.log，清掉中间产物
Clear-JobKeepPlyOnly -Dir $JobDir -PlySource $ply
Write-Step "[STEP] cleaned intermediates, kept point_cloud.ply + job.log" -Progress 100
exit 0
