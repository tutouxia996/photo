# 相册「长街景」管线（VGGT-Long++）：与传统 COLMAP+Brush 完全独立，互不影响。
# 仅在 reconstructMode=street 时由 Java 调用本脚本。
param(
  [Parameter(Mandatory = $true)][string]$JobDir,
  [Parameter(Mandatory = $true)][string]$VideoPath,
  [string]$PhotoId = "",
  [string]$Ffmpeg = "ffmpeg",
  [string]$Ffprobe = "ffprobe",
  [ValidateSet("fast", "balanced", "fine")]
  [string]$Quality = "balanced",
  # VGGT-Long++ 仓库根目录（含 weights/、可执行入口）
  [string]$VggtRoot = "",
  # 推荐指向 conda 环境的 python.exe；也可用已 PATH 的 python
  [string]$VggtPython = "",
  # 覆盖默认低显存配置（默认用本目录 configs/album_4060_8g.yaml）
  [string]$VggtConfig = "",
  # 兼容 Java 仍可能传入的传统参数（忽略，避免绑定失败）
  [string]$Colmap = "",
  [string]$Brush = "",
  [int]$AutoAdapt = 1,
  [string]$ColmapDevice = "auto",
  [int]$TargetFrames = 0,
  [int]$FrameMaxSide = 0,
  [int]$MaxSplats = 0,
  [int]$TotalSteps = 0,
  [int]$MaxResolution = 0,
  [string]$BrushExtraArgs = "",
  [int]$JpegQuality = 3,
  [int]$BrushRetry = 1,
  [string]$ExtraVideos = "",
  [string]$ImuDir = "",
  [string]$InputType = "auto",
  [int]$GeometryAssist = 0,
  [string]$OooSplatRoot = ""
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$script:JobProgress = 0
$PSScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

function Write-JobLog {
  param([string]$Line)
  try {
    $p = Join-Path $JobDir "job.log"
    Add-Content -LiteralPath $p -Value $Line -Encoding UTF8 -ErrorAction SilentlyContinue
  } catch {}
}

function Write-Step {
  param([string]$Message, [int]$Progress = -1)
  if ($Progress -ge 0) { $script:JobProgress = [Math]::Max(0, [Math]::Min(100, $Progress)) }
  Write-Host $Message
  Write-JobLog $Message
}

function Write-Status {
  param(
    [string]$Status,
    [string]$Step,
    [string]$Message = "",
    [object]$Extra = $null,
    [int]$Progress = -1
  )
  if ($Progress -ge 0) { $script:JobProgress = [Math]::Max(0, [Math]::Min(100, $Progress)) }
  $obj = [ordered]@{
    status           = $Status
    step             = $Step
    message          = $Message
    photoId          = $PhotoId
    progress         = [int]$script:JobProgress
    updatedAt        = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    reconstructMode  = "street"
    quality          = $Quality
  }
  if ($null -ne $Extra) {
    foreach ($k in $Extra.Keys) { $obj[$k] = $Extra[$k] }
  }
  if (-not (Test-Path -LiteralPath $JobDir)) {
    New-Item -ItemType Directory -Force -Path $JobDir | Out-Null
  }
  $json = ($obj | ConvertTo-Json -Compress)
  [System.IO.File]::WriteAllText((Join-Path $JobDir "status.json"), $json, (New-Object System.Text.UTF8Encoding $false))
  Write-Host ("[STATUS] {0} ({1}%) {2}" -f $Step, $script:JobProgress, $Message)
}

function Fail {
  param([string]$Message)
  Write-Step "[STEP] failed: $Message"
  Write-Status -Status "failed" -Step "failed" -Message $Message -Progress $script:JobProgress -Extra @{ error = $Message }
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
    if ($_.Name -ieq "point_cloud.ply" -or $_.Name -ieq "status.json" -or $_.Name -ieq "job.log" -or $_.Name -ieq "cover.jpg") { return }
    Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function Get-VideoDurationSec {
  param([string]$Path)
  try {
    $raw = & $Ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $Path 2>$null
    if ($raw) { return [double]$raw }
  } catch {}
  return 0.0
}

# ----- init -----
Write-Step "[STEP] street_init jobDir=$JobDir" -Progress 1
Write-Status -Status "running" -Step "init" -Message "长街景任务已启动（VGGT-Long++）" -Progress 1
if (-not (Test-Path -LiteralPath $VideoPath)) { Fail "视频不存在: $VideoPath" }
New-Item -ItemType Directory -Force -Path $JobDir | Out-Null
$__log = Join-Path $JobDir "job.log"
if (Test-Path -LiteralPath $__log) { Remove-Item -LiteralPath $__log -Force -ErrorAction SilentlyContinue }
Write-JobLog "[STEP] street_init mode=street quality=$Quality"

$q = ($Quality + "").ToLowerInvariant()
# 抽帧：略密即可；4060 8G 控制总帧上限
$fps = switch ($q) { "fast" { 4.0 }; "fine" { 8.0 }; default { 6.0 } }
$maxFrames = switch ($q) { "fast" { 240 }; "fine" { 900 }; default { 480 } }
$frameSide = switch ($q) { "fast" { 720 }; "fine" { 1280 }; default { 960 } }

$framesDir = Join-Path $JobDir "street_frames"
$vggtOut = Join-Path $JobDir "vggt_out"
New-Item -ItemType Directory -Force -Path $framesDir, $vggtOut | Out-Null
Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

$dur = Get-VideoDurationSec -Path $VideoPath
if ($dur -gt 1) {
  $ideal = [int][Math]::Ceiling($fps * $dur)
  if ($ideal -gt $maxFrames -and $maxFrames -gt 0) {
    $fps = [Math]::Max(1.0, $maxFrames / $dur)
  }
}

Write-Status -Status "running" -Step "extract_frames" -Message ("长街景抽帧中（~{0:N1} FPS，上限 {1}）" -f $fps, $maxFrames) -Progress 8
Write-Step "[STEP] extract_frames fps=$fps max=$maxFrames side=$frameSide" -Progress 8
$vf = "fps=$fps,scale='if(gt(iw,ih),$frameSide,-2)':'if(gt(iw,ih),-2,$frameSide)'"
$pattern = Join-Path $framesDir "%06d.jpg"
& $Ffmpeg -y -i $VideoPath -vf $vf -q:v $JpegQuality $pattern
if ($LASTEXITCODE -ne 0) { Fail "ffmpeg 抽帧失败 exit=$LASTEXITCODE" }

$frames = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File | Sort-Object Name)
if ($frames.Count -lt 8) { Fail "抽帧过少 ($($frames.Count))，换更长视频或提高质量档" }
Copy-Item -LiteralPath $frames[0].FullName -Destination (Join-Path $JobDir "cover.jpg") -Force
# 若仍超上限，均匀抽稀
if ($frames.Count -gt $maxFrames) {
  $keep = New-Object System.Collections.Generic.List[object]
  $step = $frames.Count / [double]$maxFrames
  for ($i = 0; $i -lt $maxFrames; $i++) {
    [void]$keep.Add($frames[[int][Math]::Floor($i * $step)])
  }
  $tmp = Join-Path $JobDir "street_frames_cap"
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  $n = 1
  foreach ($f in $keep) {
    $dest = Join-Path $tmp ("{0:D6}.jpg" -f $n)
    Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
    $n++
  }
  Remove-Item -LiteralPath $framesDir -Recurse -Force
  Rename-Item -LiteralPath $tmp -NewName "street_frames"
  $framesDir = Join-Path $JobDir "street_frames"
  $frames = @(Get-ChildItem -LiteralPath $framesDir -Filter "*.jpg" -File | Sort-Object Name)
}
Write-Status -Status "running" -Step "frames_ready" -Message ("抽帧完成 $($frames.Count) 张（长街景）") -Progress 18 -Extra @{
  frameCount = $frames.Count
  reconstructMode = "street"
}

# ----- resolve VGGT -----
if ([string]::IsNullOrWhiteSpace($VggtRoot)) {
  foreach ($c in @(
      "D:/tools/vggt-long-plus-plus",
      "D:/vggt-long-plus-plus",
      (Join-Path $PSScriptRoot "..\tools\vggt-long-plus-plus")
    )) {
    if (Test-Path -LiteralPath $c) { $VggtRoot = (Resolve-Path -LiteralPath $c).Path; break }
  }
}
if ([string]::IsNullOrWhiteSpace($VggtRoot) -or -not (Test-Path -LiteralPath $VggtRoot)) {
  Fail "未找到 VGGT-Long++ 仓库。请 clone 到 D:/tools/vggt-long-plus-plus 并按官方 README 安装权重，或在配置 album.splat.vggt-root 指定路径。"
}

$py = $VggtPython
if ([string]::IsNullOrWhiteSpace($py) -or -not (Test-Path -LiteralPath $py)) {
  if (Get-Command python -ErrorAction SilentlyContinue) { $py = (Get-Command python).Source }
  elseif (Get-Command py -ErrorAction SilentlyContinue) { $py = "py" }
  else { Fail "找不到 Python。请在 album.splat.vggt-python 配置 conda 环境的 python.exe" }
}

$cfgPath = $VggtConfig
if ([string]::IsNullOrWhiteSpace($cfgPath) -or -not (Test-Path -LiteralPath $cfgPath)) {
  $cfgPath = Join-Path $PSScriptRoot "configs\album_4060_8g.yaml"
}
if (-not (Test-Path -LiteralPath $cfgPath)) {
  Fail "缺少低显存配置: $cfgPath"
}

# 权重检查
$pi3 = Join-Path $VggtRoot "weights\Pi3\model.safetensors"
if (-not (Test-Path -LiteralPath $pi3)) {
  Fail "缺少 π³ 权重: $pi3 。请在 VGGT 仓库执行 bash scripts/download_weights.sh"
}

Write-Status -Status "running" -Step "vggt_reconstruct" -Message "VGGT-Long++ 长街景重建中（4060 8G 请耐心等待）…" -Progress 25 -Extra @{
  frameCount = $frames.Count
  reconstructMode = "street"
}
Write-Step "[STEP] vggt_reconstruct root=$VggtRoot frames=$($frames.Count) cfg=$cfgPath" -Progress 25

$env:PYTHONUNBUFFERED = "1"
$vggtLog = Join-Path $JobDir "vggt.log"
# 优先模块入口；失败再试 CLI 名
$cmdArgs = @(
  "-m", "vggt_long_plus_plus",
  "--images", $framesDir,
  "--output", $vggtOut,
  "--config", $cfgPath
)
Push-Location $VggtRoot
try {
  if ($py -eq "py") {
    & py -3 @cmdArgs 2>&1 | Tee-Object -FilePath $vggtLog | ForEach-Object {
      $_ | Out-Host
      if ($_ -match 'PROGRESS|%|frame|chunk|map') {
        $pct = [Math]::Min(85, 25 + [int]($script:JobProgress * 0.0) + 1)
        # 粗略推进
        if ($script:JobProgress -lt 80) {
          $script:JobProgress = [Math]::Min(80, $script:JobProgress + 1)
        }
      }
    }
  } else {
    & $py @cmdArgs 2>&1 | Tee-Object -FilePath $vggtLog | Out-Host
  }
  $code = $LASTEXITCODE
} finally {
  Pop-Location
}

$mapPly = Join-Path $vggtOut "final_map.ply"
if ($code -ne 0 -or -not (Test-Path -LiteralPath $mapPly)) {
  # 兼容可能的其它输出名
  $alt = @(Get-ChildItem -LiteralPath $vggtOut -Filter "*.ply" -Recurse -ErrorAction SilentlyContinue | Sort-Object Length -Descending)
  if ($alt.Count -gt 0) { $mapPly = $alt[0].FullName }
}
if (-not (Test-Path -LiteralPath $mapPly)) {
  Fail "VGGT 未产出点云（exit=$code）。请查看 job 目录 vggt.log。4060 8G 请确认已用 album_4060_8g.yaml 且安装 CUDA 版 PyTorch。"
}

Write-Status -Status "running" -Step "convert_ply" -Message "正在转换为相册可预览的 3D 格式…" -Progress 90
$convertScript = Join-Path $PSScriptRoot "points_to_gaussian_ply.py"
$viewerPly = Join-Path $JobDir "point_cloud.ply"
$maxPts = switch ($q) { "fast" { 200000 }; "fine" { 600000 }; default { 400000 } }
if ($py -eq "py") {
  & py -3 $convertScript --input $mapPly --output $viewerPly --max-points $maxPts
} else {
  & $py $convertScript --input $mapPly --output $viewerPly --max-points $maxPts
}
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $viewerPly)) {
  # 退路：直接拷贝原始点云（部分 viewer 可能不认，但仍保留文件）
  Copy-Item -LiteralPath $mapPly -Destination $viewerPly -Force
  Write-Host "[WARN] gaussian convert failed; copied raw final_map.ply"
}

$splatCount = 0
$plyBytes = 0
try {
  $plyBytes = (Get-Item -LiteralPath $viewerPly).Length
  $hdr = Get-Content -LiteralPath $viewerPly -TotalCount 40 -ErrorAction SilentlyContinue
  foreach ($hl in @($hdr)) {
    if ($hl -match 'element\s+vertex\s+(\d+)') { $splatCount = [int64]$Matches[1]; break }
  }
} catch {}

Write-Status -Status "ready" -Step "done" -Message "长街景重建完成（VGGT-Long++ / $q）" -Progress 100 -Extra @{
  frameCount      = $frames.Count
  ply             = "point_cloud.ply"
  quality         = $q
  reconstructMode = "street"
  splatCount      = $splatCount
  plyBytes        = $plyBytes
  engine          = "vggt-long-plus-plus"
}
Write-Step "[STEP] done street ply=$viewerPly points=$splatCount" -Progress 100
Clear-JobKeepPlyOnly -Dir $JobDir -PlySource $viewerPly
exit 0
