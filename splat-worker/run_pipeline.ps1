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
  [string]$ColmapDevice = "auto"
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Status {
  param(
    [string]$Status,
    [string]$Step,
    [string]$Message = "",
    [object]$Extra = $null
  )
  $obj = [ordered]@{
    status    = $Status
    step      = $Step
    message   = $Message
    photoId   = $PhotoId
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
}

function Fail {
  param([string]$Message)
  Write-Host "[STEP] failed: $Message"
  Write-Status -Status "failed" -Step "failed" -Message $Message -Extra @{ error = $Message }
  # 中间产物由 Java finally 统一清掉（需先留下 status.json 供读失败原因）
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
  Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -ieq "point_cloud.ply") { return }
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

Write-Host "[STEP] init jobDir=$JobDir"
if (-not (Test-Path -LiteralPath $VideoPath)) {
  Fail "视频不存在: $VideoPath"
}
New-Item -ItemType Directory -Force -Path $JobDir | Out-Null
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

$gpuSummary = "gpu=$($gpu.name); vramMb=$($gpu.vramMb); cc=$($gpu.computeCap); tier=$($profile.tier); colmapGpu=$($profile.colmapUseGpu); colmapCudaBuild=$colmapCuda; frames=$TargetFrames; side=$FrameMaxSide; splats=$MaxSplats; steps=$TotalSteps"
Write-Host "[STEP] gpu_adapt $gpuSummary"
@"
$gpuSummary
source=$($gpu.source)
autoAdapt=$doAutoAdapt
"@ | Set-Content -LiteralPath (Join-Path $JobDir "gpu_profile.txt") -Encoding UTF8

@"
video=$VideoPath
photoId=$PhotoId
created=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
$gpuSummary
"@ | Set-Content -LiteralPath (Join-Path $JobDir "source.txt") -Encoding UTF8

Write-Status -Status "running" -Step "gpu_adapt" -Message $gpuSummary -Extra @{
  gpuName       = $gpu.name
  vramMb        = $gpu.vramMb
  tier          = $profile.tier
  colmapUseGpu  = $profile.colmapUseGpu
  targetFrames  = $TargetFrames
  frameMaxSide  = $FrameMaxSide
  maxSplats     = $MaxSplats
  totalSteps    = $TotalSteps
}

# ----- 1) 抽帧 -----
Write-Status -Status "running" -Step "extract_frames" -Message "正在抽帧（长边 $FrameMaxSide，约 $TargetFrames 帧）"
Write-Host "[STEP] extract_frames"

$duration = 0.0
try {
  $raw = & $Ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $VideoPath 2>$null
  if ($raw) { $duration = [double]$raw.ToString().Trim() }
} catch {
  $duration = 0.0
}
if ($duration -le 0) { $duration = 60.0 }
# 短视频提高抽帧密度，给顺序匹配更多相邻重叠
if ($duration -lt 25 -and $TargetFrames -lt 90) {
  $TargetFrames = 90
  Write-Host "[STEP] short video ${duration}s -> bump TargetFrames=$TargetFrames"
}
$fps = [Math]::Max(0.05, [Math]::Round($TargetFrames / $duration, 4))
$vf = "fps=$fps,scale='if(gt(iw,ih),$FrameMaxSide,-2)':'if(gt(iw,ih),-2,$FrameMaxSide)'"
$framePattern = Join-Path $framesDir "frame_%05d.jpg"

& $Ffmpeg -y -i $VideoPath -vf $vf -q:v $JpegQuality $framePattern
if ($LASTEXITCODE -ne 0) { Fail "ffmpeg 抽帧失败 exit=$LASTEXITCODE" }

$frames = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" | Sort-Object Name)
if ($frames.Count -lt 8) { Fail "抽帧过少 ($($frames.Count))，换更长/更稳的视频或提高帧数" }

Copy-Item -LiteralPath $frames[0].FullName -Destination (Join-Path $JobDir "cover.jpg") -Force
Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
foreach ($f in $frames) {
  Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $imagesDir $f.Name) -Force
}
$copied = @(Get-ChildItem -LiteralPath $imagesDir -Filter "*.jpg")
if ($copied.Count -lt 8) {
  Fail "同步到 colmap/images 失败（仅 $($copied.Count) 张），请检查权限与磁盘空间"
}

Write-Status -Status "running" -Step "frames_ready" -Message "抽帧完成 $($frames.Count) 张" -Extra @{
  frameCount = $frames.Count
  tier       = $profile.tier
}
Write-Host "[STEP] frames_ready count=$($frames.Count)"

# ----- 2) COLMAP -----
if ([string]::IsNullOrWhiteSpace($Colmap) -or -not (Test-Path -LiteralPath $Colmap)) {
  Fail "未配置或找不到 COLMAP: $Colmap"
}
Write-Status -Status "running" -Step "colmap" -Message "COLMAP 位姿估计中（use_gpu=$($profile.colmapUseGpu)）"
Write-Host "[STEP] colmap"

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
Write-Host "[STEP] feature_extractor use_gpu=$gpuFlag"
$code = Invoke-Colmap { & $Colmap feature_extractor --database_path $db --image_path $imagesDir --ImageReader.single_camera 1 --FeatureExtraction.use_gpu $gpuFlag }
if ($code -ne 0 -and $gpuFlag -eq 1) {
  Write-Host "[STEP] feature_extractor GPU failed, fallback CPU"
  $code = Invoke-Colmap { & $Colmap feature_extractor --database_path $db --image_path $imagesDir --ImageReader.single_camera 1 --FeatureExtraction.use_gpu 0 }
}
if ($code -ne 0) {
  Fail "COLMAP feature_extractor 失败（images=$($copied.Count), exit=$code）"
}

# 视频帧是时序相邻的：顺序匹配比全量配对更稳，也更适合边走边拍
$overlap = [Math]::Min(20, [Math]::Max(8, [int][Math]::Ceiling($copied.Count / 4)))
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
if ([string]::IsNullOrWhiteSpace($model0) -or -not (Test-Path -LiteralPath (Join-Path $model0 "cameras.bin"))) {
  Fail "COLMAP 未重建出位姿。请换「绕物体慢走一圈」的短视频；纯推镜/大面积水面天空常会失败。"
}
if ($bestReg -lt $minReg) {
  Fail "COLMAP 仅注册 $bestReg/$($copied.Count) 张（需≥$minReg）。请绕拍保证各面重叠，避免快速甩动与大面积无纹理区域。"
}
# Brush 约定读 colmap/sparse/0
$sparse0 = Join-Path $sparseDir "0"
if ($model0 -ne $sparse0) {
  if (Test-Path -LiteralPath $sparse0) { Remove-Item -LiteralPath $sparse0 -Recurse -Force }
  Move-Item -LiteralPath $model0 -Destination $sparse0 -Force
}

Write-Status -Status "running" -Step "colmap_ready" -Message "COLMAP 完成（注册 $bestReg/$($copied.Count)）" -Extra @{
  frameCount      = $frames.Count
  registeredImages = $bestReg
}
Write-Host "[STEP] colmap_ready registered=$bestReg/$($copied.Count)"

# ----- 3) Brush -----
if ([string]::IsNullOrWhiteSpace($Brush) -or -not (Test-Path -LiteralPath $Brush)) {
  Fail "未配置或找不到 Brush CLI: $Brush （请在 application-local.yml 配置 album.splat.brush-path）"
}

$brushHint = if ($gpu.hasNvidia) { "Brush 训练中（$($gpu.name), $($gpu.vramMb)MB）" } else { "Brush 训练中（无独显，会较慢）" }
Write-Status -Status "running" -Step "brush_train" -Message $brushHint -Extra @{ frameCount = $frames.Count; tier = $profile.tier }
Write-Host "[STEP] brush_train"

$exportName = "point_cloud.ply"
$brushArgs = @(
  $colmapDir,
  "--total-steps", "$TotalSteps",
  "--max-splats", "$MaxSplats",
  "--max-resolution", "$MaxResolution",
  "--export-every", "$TotalSteps",
  "--export-path", $exportDir,
  "--export-name", $exportName
)
if (-not [string]::IsNullOrWhiteSpace($BrushExtraArgs)) {
  $brushArgs += ($BrushExtraArgs -split '\s+' | Where-Object { $_ -ne "" })
}

Write-Host "[STEP] brush cmdline: $Brush $($brushArgs -join ' ')"
& $Brush @brushArgs
$brushCode = $LASTEXITCODE

$ply = Join-Path $exportDir $exportName
if (-not (Test-Path -LiteralPath $ply)) {
  $candidates = @(Get-ChildItem -LiteralPath $exportDir -Filter "*.ply" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
  if ($candidates.Count -gt 0) {
    Copy-Item -LiteralPath $candidates[0].FullName -Destination $ply -Force
  }
}

if (-not (Test-Path -LiteralPath $ply) -or ((Get-Item -LiteralPath $ply).Length -le 0)) {
  Fail "Brush 未产出 PLY（exit=$brushCode）。可改 brushExtraArgs 兼容 CLI，或先用 GUI 验证。"
}

Write-Status -Status "ready" -Step "done" -Message "重建完成（$($profile.tier)）" -Extra @{
  frameCount = $frames.Count
  ply        = "point_cloud.ply"
  tier       = $profile.tier
  gpuName    = $gpu.name
}
Write-Host "[STEP] done ply=$ply tier=$($profile.tier)"
# 成功：只保留最终 3D 模型，抽帧/COLMAP/日志一并删掉
Clear-JobKeepPlyOnly -Dir $JobDir -PlySource $ply
Write-Host "[STEP] cleaned intermediates, kept point_cloud.ply"
exit 0
