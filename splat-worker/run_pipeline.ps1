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
  [string]$ExtraVideos = ""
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

  switch ($tier) {
    "gpu4" {
      $p = @{
        tier = $tier; targetFrames = 50; frameMaxSide = 720; maxResolution = 720
        maxSplats = 300000; totalSteps = 7000
      }
    }
    "gpu6" {
      $p = @{
        tier = $tier; targetFrames = 70; frameMaxSide = 960; maxResolution = 960
        maxSplats = 600000; totalSteps = 10000
      }
    }
    "gpu8" {
      $p = @{
        tier = $tier; targetFrames = 90; frameMaxSide = 1080; maxResolution = 1080
        maxSplats = 1000000; totalSteps = 15000
      }
    }
    "gpu12" {
      $p = @{
        tier = $tier; targetFrames = 120; frameMaxSide = 1280; maxResolution = 1280
        maxSplats = 2000000; totalSteps = 20000
      }
    }
    "gpu16" {
      $p = @{
        tier = $tier; targetFrames = 150; frameMaxSide = 1600; maxResolution = 1600
        maxSplats = 3000000; totalSteps = 30000
      }
    }
    default {
      $p = @{
        tier = "cpu"; targetFrames = 40; frameMaxSide = 640; maxResolution = 640
        maxSplats = 200000; totalSteps = 5000
      }
    }
  }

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

# 质量档位：在显卡适配结果上再缩放（快/均衡/精细）
$q = ($Quality + "").ToLowerInvariant()
switch ($q) {
  "fast" {
    $TargetFrames = [Math]::Max(24, [int][Math]::Round($TargetFrames * 0.7))
    $FrameMaxSide = [Math]::Max(480, [int][Math]::Round($FrameMaxSide * 0.85))
    $MaxSplats = [Math]::Max(80000, [int][Math]::Round($MaxSplats * 0.55))
    $TotalSteps = [Math]::Max(3000, [int][Math]::Round($TotalSteps * 0.55))
    $MaxResolution = [Math]::Max(480, [int][Math]::Round($MaxResolution * 0.85))
  }
  "fine" {
    $TargetFrames = [Math]::Max($TargetFrames, [int][Math]::Round($TargetFrames * 1.35))
    $FrameMaxSide = [Math]::Min(1920, [int][Math]::Round($FrameMaxSide * 1.15))
    $MaxSplats = [int][Math]::Round($MaxSplats * 1.35)
    $TotalSteps = [int][Math]::Round($TotalSteps * 1.4)
    $MaxResolution = [Math]::Min(1600, [int][Math]::Round($MaxResolution * 1.15))
  }
  default { $q = "balanced" }
}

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
Write-Status -Status "running" -Step "extract_frames" -Message "正在抽帧（$videoCount 段，长边 $FrameMaxSide，约每段 $TargetFrames 帧）" -Progress 8
Write-Step "[STEP] extract_frames videos=$videoCount" -Progress 8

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

Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

$framesPerVideo = $TargetFrames
if ($videoCount -gt 1) {
  # 多段时每段略减，避免总帧爆炸；至少每段 28 帧
  $framesPerVideo = [Math]::Max(28, [int][Math]::Round($TargetFrames * 0.75))
}

for ($vi = 0; $vi -lt $videoCount; $vi++) {
  $vPath = $videoList[$vi]
  $prefix = ("v{0:D2}_" -f $vi)
  $segDir = Join-Path $framesDir ("seg_{0:D2}" -f $vi)
  New-Item -ItemType Directory -Force -Path $segDir | Out-Null
  $duration = Get-VideoDurationSec -Path $vPath
  $segTarget = $framesPerVideo
  if ($duration -lt 25 -and $segTarget -lt 70) {
    $segTarget = 70
  }
  $fps = [Math]::Max(0.05, [Math]::Round($segTarget / $duration, 4))
  $vf = "fps=$fps,scale='if(gt(iw,ih),$FrameMaxSide,-2)':'if(gt(iw,ih),-2,$FrameMaxSide)'"
  $framePattern = Join-Path $segDir "frame_%05d.jpg"
  Write-Step "[STEP] extract seg=$vi duration=${duration}s fps=$fps -> $prefix" -Progress (8 + [Math]::Min(8, $vi + 1))
  & $Ffmpeg -y -i $vPath -vf $vf -q:v $JpegQuality $framePattern
  if ($LASTEXITCODE -ne 0) { Fail "ffmpeg 抽帧失败（第 $($vi+1) 段）exit=$LASTEXITCODE" }
  $segFrames = @(Get-ChildItem -LiteralPath $segDir -Filter "*.jpg" | Sort-Object Name)
  if ($segFrames.Count -lt 5) {
    Fail "第 $($vi+1) 段抽帧过少 ($($segFrames.Count))"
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

$frames = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File | Sort-Object Name)
$copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File | Sort-Object Name)
if ($copied.Count -lt 8) {
  Fail "抽帧过少 ($($copied.Count))，换更长/更稳的视频或提高帧数"
}

Write-Status -Status "running" -Step "frames_ready" -Message "抽帧完成 $($copied.Count) 张（$videoCount 段）" -Progress 18 -Extra @{
  frameCount = $copied.Count
  videoCount = $videoCount
  tier       = $profile.tier
  quality    = $q
  pano       = $isPano
}
Write-Step "[STEP] frames_ready count=$($copied.Count) videos=$videoCount pano=$isPano" -Progress 18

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

$gpuFlag = if ($profile.colmapUseGpu) { 1 } else { 0 }
# 全景六面朝向不同，不要强制 single_camera
$singleCam = if ($isPano) { 0 } else { 1 }
Write-Step "[STEP] feature_extractor use_gpu=$gpuFlag single_camera=$singleCam" -Progress 32
$code = Invoke-Colmap { & $Colmap feature_extractor --database_path $db --image_path $imagesDir --ImageReader.single_camera $singleCam --FeatureExtraction.use_gpu $gpuFlag }
if ($code -ne 0 -and $gpuFlag -eq 1) {
  Write-Step "[STEP] feature_extractor GPU failed, fallback CPU" -Progress 32
  $code = Invoke-Colmap { & $Colmap feature_extractor --database_path $db --image_path $imagesDir --ImageReader.single_camera $singleCam --FeatureExtraction.use_gpu 0 }
}
if ($code -ne 0) {
  Fail "COLMAP feature_extractor 失败（images=$($copied.Count), exit=$code）"
}

# 单段：顺序匹配；多段或帧数不多：穷举匹配以便跨段连上
$overlap = [Math]::Min(24, [Math]::Max(8, [int][Math]::Ceiling($copied.Count / 4)))
$useExhaustive = ($videoCount -gt 1 -and $copied.Count -le 160) -or ($copied.Count -le 48)
if ($useExhaustive) {
  Write-Host "[STEP] exhaustive_matcher use_gpu=$gpuFlag (videos=$videoCount images=$($copied.Count))"
  $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag }
  if ($code -ne 0 -and $gpuFlag -eq 1) {
    Write-Host "[STEP] matcher GPU failed, fallback CPU"
    $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu 0 }
  }
  if ($code -ne 0) { Fail "COLMAP exhaustive_matcher 失败 exit=$code" }
} else {
  Write-Host "[STEP] sequential_matcher use_gpu=$gpuFlag overlap=$overlap"
  $code = Invoke-Colmap {
    & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag `
      --SequentialMatching.overlap $overlap --SequentialMatching.quadratic_overlap 1
  }
  if ($code -ne 0 -and $gpuFlag -eq 1) {
    Write-Host "[STEP] matcher GPU failed, fallback CPU"
    $code = Invoke-Colmap {
      & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu 0 `
        --SequentialMatching.overlap $overlap --SequentialMatching.quadratic_overlap 1
    }
  }
  if ($code -ne 0) { Fail "COLMAP sequential_matcher 失败 exit=$code" }
}

# 放宽前向运动/三角化角：手机风景、边走边拍常见纯前向运动，默认会拒掉初始对
Write-Host "[STEP] mapper (video-friendly)"
$code = Invoke-Colmap {
  & $Colmap mapper --database_path $db --image_path $imagesDir --output_path $sparseDir `
    --Mapper.multiple_models 0 `
    --Mapper.init_min_tri_angle 4 `
    --Mapper.init_max_forward_motion 1 `
    --Mapper.init_min_num_inliers 40 `
    --Mapper.abs_pose_min_num_inliers 15 `
    --Mapper.abs_pose_min_inlier_ratio 0.15 `
    --Mapper.filter_min_tri_angle 1.0 `
    --Mapper.min_num_matches 10
}
if ($code -ne 0) {
  Fail "COLMAP mapper 失败 exit=$code（重叠不够或运动过大）。尽量绕物体慢走一圈，避免纯推镜。"
}

# 选注册图像最多的 sparse 模型（multiple_models=0 时通常为 0）
$model0 = $null
$bestReg = -1
Get-ChildItem -LiteralPath $sparseDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
  $cand = $_.FullName
  $txtDir = Join-Path $JobDir ("_model_txt_" + $_.Name)
  if (Test-Path -LiteralPath $txtDir) { Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue }
  New-Item -ItemType Directory -Force -Path $txtDir | Out-Null
  & $Colmap model_converter --input_path $cand --output_path $txtDir --output_type TXT 2>$null | Out-Null
  $imgTxt = Join-Path $txtDir "images.txt"
  $reg = 0
  if (Test-Path -LiteralPath $imgTxt) {
    # images.txt：每个注册图像占两行，非 # 且非空行中偶数索引行为 NAME 行……更稳：统计含图片扩展名的行
    $reg = @(Get-Content -LiteralPath $imgTxt | Where-Object {
      $_ -and ($_ -notmatch '^\s*#') -and ($_ -match '\.(jpg|jpeg|png|JPG|JPEG|PNG)\s*$')
    }).Count
  }
  Write-Host "[STEP] sparse model $($_.Name) registered=$reg"
  if ($reg -gt $bestReg) {
    $bestReg = $reg
    $model0 = $cand
  }
  Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue
}

$minReg = [Math]::Max(8, [int][Math]::Ceiling($copied.Count * 0.25))
$sfmNeedBridge = [string]::IsNullOrWhiteSpace($model0) -or
  -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin")) -or
  ($bestReg -lt $minReg)

# 注册不足时：加密抽帧再跑一轮 SfM（对齐 OOOSplat 补帧思路，只重试 1 次）
if ($sfmNeedBridge -and -not $isPano) {
  Write-Step "[STEP] bridge_frames prevReg=$bestReg/$($copied.Count) min=$minReg" -Progress 40
  Write-Status -Status "running" -Step "bridge_frames" -Message "位姿注册不足（$bestReg/$($copied.Count)），正在加密抽帧并重试…" -Progress 40 -Extra @{
    frameCount       = $copied.Count
    registeredImages = [Math]::Max(0, $bestReg)
  }
  $framesPerVideo = [Math]::Min(140, [Math]::Max($framesPerVideo + 20, [int][Math]::Round($framesPerVideo * 1.55)))
  Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
  Get-ChildItem -LiteralPath $framesDir -Directory -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

  for ($vi = 0; $vi -lt $videoCount; $vi++) {
    $vPath = $videoList[$vi]
    $prefix = ("v{0:D2}_" -f $vi)
    $segDir = Join-Path $framesDir ("seg_{0:D2}" -f $vi)
    New-Item -ItemType Directory -Force -Path $segDir | Out-Null
    $duration = Get-VideoDurationSec -Path $vPath
    $segTarget = $framesPerVideo
    if ($duration -lt 25 -and $segTarget -lt 90) { $segTarget = 90 }
    $fps = [Math]::Max(0.05, [Math]::Round($segTarget / $duration, 4))
    $vf = "fps=$fps,scale='if(gt(iw,ih),$FrameMaxSide,-2)':'if(gt(iw,ih),-2,$FrameMaxSide)'"
    $framePattern = Join-Path $segDir "frame_%05d.jpg"
    Write-Host "[STEP] bridge extract seg=$vi fps=$fps"
    & $Ffmpeg -y -i $vPath -vf $vf -q:v $JpegQuality $framePattern
    if ($LASTEXITCODE -ne 0) { Fail "补帧抽帧失败（第 $($vi+1) 段）exit=$LASTEXITCODE" }
    $segFrames = @(Get-ChildItem -LiteralPath $segDir -Filter "*.jpg" | Sort-Object Name)
    if ($segFrames.Count -lt 5) { Fail "补帧后第 $($vi+1) 段过少 ($($segFrames.Count))" }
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
  if ($copied.Count -lt 8) { Fail "补帧后图像过少 ($($copied.Count))" }

  if (Test-Path -LiteralPath $db) { Remove-Item -LiteralPath $db -Force }
  if (Test-Path -LiteralPath $sparseDir) { Remove-Item -LiteralPath $sparseDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $sparseDir | Out-Null

  Write-Status -Status "running" -Step "colmap_retry" -Message "补帧后重新位姿估计（$($copied.Count) 张）…" -Progress 45 -Extra @{
    frameCount = $copied.Count
  }
  $code = Invoke-Colmap { & $Colmap feature_extractor --database_path $db --image_path $imagesDir --ImageReader.single_camera $singleCam --FeatureExtraction.use_gpu $gpuFlag }
  if ($code -ne 0 -and $gpuFlag -eq 1) {
    $code = Invoke-Colmap { & $Colmap feature_extractor --database_path $db --image_path $imagesDir --ImageReader.single_camera $singleCam --FeatureExtraction.use_gpu 0 }
  }
  if ($code -ne 0) { Fail "补帧后 feature_extractor 仍失败 exit=$code" }

  $useExhaustive = ($videoCount -gt 1 -and $copied.Count -le 180) -or ($copied.Count -le 64)
  if ($useExhaustive) {
    $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag }
    if ($code -ne 0 -and $gpuFlag -eq 1) {
      $code = Invoke-Colmap { & $Colmap exhaustive_matcher --database_path $db --FeatureMatching.use_gpu 0 }
    }
  } else {
    $overlap = [Math]::Min(28, [Math]::Max(10, [int][Math]::Ceiling($copied.Count / 4)))
    $code = Invoke-Colmap {
      & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu $gpuFlag `
        --SequentialMatching.overlap $overlap --SequentialMatching.quadratic_overlap 1
    }
    if ($code -ne 0 -and $gpuFlag -eq 1) {
      $code = Invoke-Colmap {
        & $Colmap sequential_matcher --database_path $db --FeatureMatching.use_gpu 0 `
          --SequentialMatching.overlap $overlap --SequentialMatching.quadratic_overlap 1
      }
    }
  }
  if ($code -ne 0) { Fail "补帧后匹配失败 exit=$code" }

  $code = Invoke-Colmap {
    & $Colmap mapper --database_path $db --image_path $imagesDir --output_path $sparseDir `
      --Mapper.multiple_models 0 `
      --Mapper.init_min_tri_angle 3 `
      --Mapper.init_max_forward_motion 1 `
      --Mapper.init_min_num_inliers 30 `
      --Mapper.abs_pose_min_num_inliers 12 `
      --Mapper.abs_pose_min_inlier_ratio 0.12 `
      --Mapper.filter_min_tri_angle 0.8 `
      --Mapper.min_num_matches 8
  }
  if ($code -ne 0) {
    Fail "补帧后 mapper 仍失败。请左右扫着拍或补一段绕拍视频后再用「补拍」合并。"
  }

  $model0 = $null
  $bestReg = -1
  Get-ChildItem -LiteralPath $sparseDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $cand = $_.FullName
    $txtDir = Join-Path $JobDir ("_model_txt_" + $_.Name)
    if (Test-Path -LiteralPath $txtDir) { Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $txtDir | Out-Null
    & $Colmap model_converter --input_path $cand --output_path $txtDir --output_type TXT 2>$null | Out-Null
    $imgTxt = Join-Path $txtDir "images.txt"
    $reg = 0
    if (Test-Path -LiteralPath $imgTxt) {
      $reg = @(Get-Content -LiteralPath $imgTxt | Where-Object {
        $_ -and ($_ -notmatch '^\s*#') -and ($_ -match '\.(jpg|jpeg|png|JPG|JPEG|PNG)\s*$')
      }).Count
    }
    Write-Host "[STEP] bridge sparse $($_.Name) registered=$reg"
    if ($reg -gt $bestReg) { $bestReg = $reg; $model0 = $cand }
    Remove-Item -LiteralPath $txtDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  $minReg = [Math]::Max(8, [int][Math]::Ceiling($copied.Count * 0.22))
}

if ([string]::IsNullOrWhiteSpace($model0) -or -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin"))) {
  Fail "COLMAP 未重建出位姿。请换「绕物体慢走一圈」的短视频；纯推镜/大面积水面天空常会失败。"
}
if ($bestReg -lt $minReg) {
  Fail "COLMAP 仅注册 $bestReg/$($copied.Count) 张（需≥$minReg）。可勾选「补拍」合并另一段，或左右扫着拍增加重叠。"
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

Write-Status -Status "running" -Step "colmap_ready" -Message "COLMAP 完成（注册 $bestReg/$($copied.Count)，$videoCount 段）" -Progress 55 -Extra @{
  frameCount       = $copied.Count
  registeredImages = $bestReg
  videoCount       = $videoCount
  quality          = $q
  points3d         = $points3dCount
}
Write-Step "[STEP] colmap_ready registered=$bestReg/$($copied.Count) points3d=$points3dCount" -Progress 55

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

# ----- 3) Brush -----
if ([string]::IsNullOrWhiteSpace($Brush) -or -not (Test-Path -LiteralPath $Brush)) {
  Fail "未配置或找不到 Brush CLI: $Brush （请在 application-local.yml 配置 album.splat.brush-path）"
}

$brushHint = if ($gpu.hasNvidia) { "Brush 训练中（$($gpu.name), $($gpu.vramMb)MB, $q）" } else { "Brush 训练中（无独显，会较慢）" }
Write-Status -Status "running" -Step "brush_train" -Message $brushHint -Progress 62 -Extra @{
  frameCount = $frames.Count
  tier       = $profile.tier
  quality    = $q
}
Write-Step "[STEP] brush_train" -Progress 62

$exportName = "point_cloud.ply"
function Invoke-BrushOnce {
  param([int]$Splats, [int]$Steps, [int]$Res)
  if (Test-Path -LiteralPath $exportDir) {
    Get-ChildItem -LiteralPath $exportDir -Filter "*.ply" -ErrorAction SilentlyContinue |
      Remove-Item -Force -ErrorAction SilentlyContinue
  } else {
    New-Item -ItemType Directory -Force -Path $exportDir | Out-Null
  }
  $args = @(
    $colmapDir,
    "--total-steps", "$Steps",
    "--max-splats", "$Splats",
    "--max-resolution", "$Res",
    "--export-every", "$Steps",
    "--export-path", $exportDir,
    "--export-name", $exportName
  )
  if (-not [string]::IsNullOrWhiteSpace($BrushExtraArgs)) {
    $args += ($BrushExtraArgs -split '\s+' | Where-Object { $_ -ne "" })
  }
  Write-Step "[STEP] brush cmdline: $Brush $($args -join ' ')" -Progress 65
  & $Brush @args
  return $LASTEXITCODE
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
$brushCode = Invoke-BrushOnce -Splats $trySplats -Steps $trySteps -Res $tryRes
$ply = Find-BrushPly
$retriesLeft = [Math]::Max(0, $BrushRetry)
while (($null -eq $ply) -and $retriesLeft -gt 0) {
  $retriesLeft--
  $trySplats = [Math]::Max(50000, [int][Math]::Round($trySplats * 0.55))
  $trySteps = [Math]::Max(2500, [int][Math]::Round($trySteps * 0.75))
  $tryRes = [Math]::Max(480, [int][Math]::Round($tryRes * 0.85))
  Write-Step "[STEP] brush retry reduced splats=$trySplats steps=$trySteps res=$tryRes" -Progress 70
  Write-Status -Status "running" -Step "brush_retry" -Message "显存可能不足，降点重试（max-splats=$trySplats）…" -Progress 70 -Extra @{
    maxSplats = $trySplats
    quality   = $q
  }
  $brushCode = Invoke-BrushOnce -Splats $trySplats -Steps $trySteps -Res $tryRes
  $ply = Find-BrushPly
}

if ($null -eq $ply) {
  Fail "Brush 未产出 PLY（exit=$brushCode）。可改用「快速」档，或检查 brush 路径/显存。"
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

$doneMsg = "重建完成（$($profile.tier)/$q$(if($isPano){'/pano'} else {''})）"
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
