# 一键安装本机 3D 高斯工具：解压 COLMAP / Brush / ffmpeg，写入配置，可选执行 SQL
# 用法：双击同目录 install-3dgs.bat，或在部署包根目录执行本脚本
param(
  # 部署机默认 E:（与开发机 D: 盘符对调）；可传参覆盖，例如 -ToolsRoot D:\tools
  [string]$ToolsRoot = "E:\tools",
  [string]$FfmpegRoot = "E:\ffmpeg",
  [string]$UploadRoot = "E:\uploadPath\album",
  [switch]$SkipSql,
  [switch]$NoPause
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Step([string]$msg) { Write-Host ""; Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg) { Write-Host "[OK] $msg" -ForegroundColor Green }
function Write-Warn([string]$msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Fail([string]$msg) { Write-Host "[FAIL] $msg" -ForegroundColor Red }

function Find-UpFile([string]$startDir, [string]$relativePath, [int]$maxUp = 6) {
  $dir = (Resolve-Path -LiteralPath $startDir).Path
  for ($i = 0; $i -le $maxUp; $i++) {
    $cand = Join-Path $dir $relativePath
    if (Test-Path -LiteralPath $cand) { return (Resolve-Path -LiteralPath $cand).Path }
    $parent = Split-Path -Parent $dir
    if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $dir) { break }
    $dir = $parent
  }
  return $null
}

function Expand-ZipSmart {
  param([string]$ZipPath, [string]$DestDir)
  if (-not (Test-Path -LiteralPath $ZipPath)) { throw "缺少安装包: $ZipPath" }
  if (Test-Path -LiteralPath $DestDir) {
    Remove-Item -LiteralPath $DestDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
  $tmp = Join-Path $env:TEMP ("3dgs_extract_" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  try {
    Expand-Archive -LiteralPath $ZipPath -DestinationPath $tmp -Force
    $children = @(Get-ChildItem -LiteralPath $tmp -Force)
    if ($children.Count -eq 1 -and $children[0].PSIsContainer) {
      Copy-Item -Path (Join-Path $children[0].FullName "*") -Destination $DestDir -Recurse -Force
    } else {
      Copy-Item -Path (Join-Path $tmp "*") -Destination $DestDir -Recurse -Force
    }
  } finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function Find-ExeUnder([string]$root, [string[]]$names) {
  foreach ($n in $names) {
    $hits = @(Get-ChildItem -LiteralPath $root -Recurse -Filter $n -File -ErrorAction SilentlyContinue)
    if ($hits.Count -gt 0) { return $hits[0].FullName }
  }
  return $null
}

function Ensure-Dir([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) {
    New-Item -ItemType Directory -Force -Path $path | Out-Null
  }
}

function Set-OrInsertYamlLine {
  param(
    [ref]$Text,
    [string]$KeyPattern,
    [string]$NewLine,
    [string]$InsertAfterPattern = $null
  )
  $content = $Text.Value
  # 替换时用 NewLine 整行覆盖（含正确缩进），可修好顶格写坏的 key
  if ($content -match "(?m)^([ \t]*)$KeyPattern\s*:") {
    $Text.Value = [regex]::Replace($content, "(?m)^[ \t]*$KeyPattern\s*:.*$", $NewLine, 1)
    return
  }
  if ($InsertAfterPattern -and $content -match "(?m)^([ \t]*)$InsertAfterPattern\s*:") {
    $Text.Value = [regex]::Replace(
      $content,
      "(?m)^([ \t]*$InsertAfterPattern\s*:.*)$",
      "`$1`r`n$NewLine",
      1
    )
    return
  }
  # 找不到则追加到 album: 块附近；再不行文件末尾
  if ($content -match "(?m)^album\s*:") {
    $Text.Value = [regex]::Replace($content, "(?m)^(album\s*:)\s*$", "`$1`r`n$NewLine", 1)
    if ($Text.Value -eq $content) {
      $Text.Value = [regex]::Replace($content, "(?m)^(album\s*:)", "`$1`r`n$NewLine", 1)
    }
  } else {
    $Text.Value = $content.TrimEnd() + "`r`n`r`nalbum:`r`n$NewLine`r`n"
  }
}

# 把 album 下常见顶格路径键拉回两空格缩进，避免 Spring YAML 启动失败
function Repair-AlbumYamlIndent {
  param([ref]$Text)
  $keys = @(
    "ffprobePath", "ffmpegPath", "splatPath",
    "uploadPath", "thumbPath", "proxyPath", "localRoot"
  )
  $t = $Text.Value
  foreach ($k in $keys) {
    # 仅修「行首无缩进」的坏行；已缩进的不动
    $t = [regex]::Replace($t, "(?m)^($k\s*:.*)$", "  `$1")
  }
  $Text.Value = $t
}

function Ensure-SplatConfig {
  param(
    [string]$YmlPath,
    [string]$PipelineScript,
    [string]$ColmapPath,
    [string]$BrushPath,
    [string]$FfmpegPath,
    [string]$FfprobePath,
    [string]$SplatPath
  )
  if (-not (Test-Path -LiteralPath $YmlPath)) {
    throw "找不到配置文件: $YmlPath"
  }
  $raw = Get-Content -LiteralPath $YmlPath -Raw -Encoding UTF8
  if ($null -eq $raw) { $raw = "" }

  # 路径统一正斜杠，YAML 更稳
  $p = @{
    pipeline = ($PipelineScript -replace '\\', '/')
    colmap   = ($ColmapPath -replace '\\', '/')
    brush    = ($BrushPath -replace '\\', '/')
    ffmpeg   = ($FfmpegPath -replace '\\', '/')
    ffprobe  = ($FfprobePath -replace '\\', '/')
    splat    = ($SplatPath -replace '\\', '/')
  }

  $t = $raw
  Repair-AlbumYamlIndent ([ref]$t)
  Set-OrInsertYamlLine ([ref]$t) "splatPath" "  splatPath: $($p.splat)" "album"
  Set-OrInsertYamlLine ([ref]$t) "ffmpegPath" "  ffmpegPath: $($p.ffmpeg)" "album"
  Set-OrInsertYamlLine ([ref]$t) "ffprobePath" "  ffprobePath: $($p.ffprobe)" "album"

  if ($t -notmatch "(?m)^[ \t]*splat\s*:") {
    # 插入完整 splat 块
    $block = @"
  splat:
    enabled: true
    concurrency: 1
    pipelineScript: $($p.pipeline)
    colmapPath: $($p.colmap)
    brushPath: $($p.brush)
    autoAdapt: true
    colmapDevice: auto
    targetFrames: 0
    frameMaxSide: 0
    maxSplats: 0
    totalSteps: 0
    maxResolution: 0
    timeoutHours: 24
"@
    if ($t -match "(?m)^[ \t]*splatPath\s*:") {
      $t = [regex]::Replace($t, "(?m)^([ \t]*splatPath\s*:.*)$", "`$1`r`n$block", 1)
    } else {
      $t = $t.TrimEnd() + "`r`n`r`nalbum:`r`n$block`r`n"
    }
  } else {
    # 确保 enabled / 路径
    if ($t -notmatch "(?m)^[ \t]*enabled\s*:") {
      $t = [regex]::Replace($t, "(?m)^([ \t]*splat\s*:)\s*$", "`$1`r`n    enabled: true", 1)
    } else {
      $t = [regex]::Replace($t, "(?m)^([ \t]*)enabled\s*:.*$", '${1}enabled: true', 1)
    }
    Set-OrInsertYamlLine ([ref]$t) "pipelineScript" "    pipelineScript: $($p.pipeline)" "splat"
    $streetSibling = ($PipelineScript -replace 'run_pipeline\.ps1$', 'run_pipeline_street.ps1') -replace '\\', '/'
    if (Test-Path -LiteralPath ($streetSibling -replace '/', '\')) {
      Set-OrInsertYamlLine ([ref]$t) "streetPipelineScript" "    streetPipelineScript: $streetSibling" "splat"
    }
    Set-OrInsertYamlLine ([ref]$t) "colmapPath" "    colmapPath: $($p.colmap)" "splat"
    Set-OrInsertYamlLine ([ref]$t) "brushPath" "    brushPath: $($p.brush)" "splat"
    if ($t -notmatch "(?m)^[ \t]*autoAdapt\s*:") {
      Set-OrInsertYamlLine ([ref]$t) "autoAdapt" "    autoAdapt: true" "splat"
    }
  }

  # 去掉误留的整段注释掉的旧 splat（可选，避免混淆）——不强制删除用户注释

  $utf8NoBom = New-Object System.Text.UTF8Encoding $false
  [System.IO.File]::WriteAllText($YmlPath, $t, $utf8NoBom)
}

# ----- 定位部署包 / 仓库根 -----
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$deployRoot = (Resolve-Path -LiteralPath (Join-Path $scriptDir "..")).Path

Write-Host ""
Write-Host "===== 本机 3D 高斯一键安装 =====" -ForegroundColor Yellow
Write-Host "Deploy/root: $deployRoot"
Write-Host ""

$pkgDir = $null
foreach ($c in @(
    (Join-Path $deployRoot "3dgs-packages"),
    (Join-Path $deployRoot "tools\3dgs-packages"),
    (Find-UpFile $scriptDir "tools\3dgs-packages")
  )) {
  if ($c -and (Test-Path -LiteralPath $c)) { $pkgDir = (Resolve-Path -LiteralPath $c).Path; break }
}
if (-not $pkgDir) {
  Write-Fail "找不到安装包目录 3dgs-packages（请把 tools/3dgs-packages 打进部署包，或在仓库内运行）"
  if (-not $NoPause) { Read-Host "按 Enter 退出" }
  exit 1
}
Write-Ok "安装包目录: $pkgDir"

$colmapZip = Join-Path $pkgDir "colmap-x64-windows-nocuda.zip"
$brushZip = Join-Path $pkgDir "brush-app-x86_64-pc-windows-msvc.zip"
$ffmpegZip = Join-Path $pkgDir "ffmpeg-release-essentials-bin.zip"

# splat-worker
$workerSrc = $null
foreach ($c in @(
    (Join-Path $deployRoot "splat-worker\run_pipeline.ps1"),
    (Find-UpFile $scriptDir "splat-worker\run_pipeline.ps1")
  )) {
  if ($c -and (Test-Path -LiteralPath $c)) { $workerSrc = (Resolve-Path -LiteralPath $c).Path; break }
}
if (-not $workerSrc) {
  Write-Fail "找不到 splat-worker\run_pipeline.ps1"
  if (-not $NoPause) { Read-Host "按 Enter 退出" }
  exit 1
}

$workerDestDir = Join-Path $deployRoot "splat-worker"
Ensure-Dir $workerDestDir
$workerDest = Join-Path $workerDestDir "run_pipeline.ps1"
if ($workerSrc -ne $workerDest) {
  Copy-Item -LiteralPath $workerSrc -Destination $workerDest -Force
  # 顺带拷说明/bat（有则复制）
  $srcWorkerDir = Split-Path -Parent $workerSrc
  Get-ChildItem -LiteralPath $srcWorkerDir -File -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -match '^(README|01_|02_|03_|config\.example|mark_ready)') {
      Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $workerDestDir $_.Name) -Force
    }
  }
}
Write-Ok "Worker: $workerDest"

try {
  Write-Step "1/5 解压 COLMAP -> $ToolsRoot\COLMAP"
  $colmapDir = Join-Path $ToolsRoot "COLMAP"
  Expand-ZipSmart -ZipPath $colmapZip -DestDir $colmapDir
  $colmapExe = Find-ExeUnder $colmapDir @("colmap.exe")
  if (-not $colmapExe) { throw "解压后未找到 colmap.exe" }
  # 若 exe 不在 bin\colmap.exe，尽量整理到标准布局（仅当 bin 不存在时）
  $wantColmap = Join-Path $colmapDir "bin\colmap.exe"
  if ($colmapExe -ne $wantColmap -and -not (Test-Path -LiteralPath $wantColmap)) {
    $binDir = Join-Path $colmapDir "bin"
    Ensure-Dir $binDir
    # 若已有含 bin 的嵌套，上面 Expand 已摊平；否则复制 exe
    if (-not (Test-Path -LiteralPath $wantColmap)) {
      Copy-Item -LiteralPath $colmapExe -Destination $wantColmap -Force
    }
    $colmapExe = $wantColmap
  }
  Write-Ok "COLMAP: $colmapExe"

  Write-Step "2/5 解压 Brush -> $ToolsRoot\brush"
  $brushDir = Join-Path $ToolsRoot "brush"
  Expand-ZipSmart -ZipPath $brushZip -DestDir $brushDir
  $brushExe = Find-ExeUnder $brushDir @("brush_app.exe", "brush.exe")
  if (-not $brushExe) { throw "解压后未找到 brush_app.exe / brush.exe" }
  Write-Ok "Brush: $brushExe"

  Write-Step "3/5 解压 ffmpeg -> $FfmpegRoot\bin"
  $ffmpegBin = Join-Path $FfmpegRoot "bin"
  Ensure-Dir $FfmpegRoot
  Expand-ZipSmart -ZipPath $ffmpegZip -DestDir $ffmpegBin
  # essentials 完整包可能是 ffmpeg-xxx/bin/...，再找一层
  $ffmpegExe = Find-ExeUnder $FfmpegRoot @("ffmpeg.exe")
  $ffprobeExe = Find-ExeUnder $FfmpegRoot @("ffprobe.exe")
  if (-not $ffmpegExe -or -not $ffprobeExe) { throw "解压后未找到 ffmpeg.exe / ffprobe.exe" }
  # 统一落到 D:\ffmpeg\bin
  if ((Split-Path -Parent $ffmpegExe) -ne $ffmpegBin) {
    Ensure-Dir $ffmpegBin
    Copy-Item -LiteralPath $ffmpegExe -Destination (Join-Path $ffmpegBin "ffmpeg.exe") -Force
    Copy-Item -LiteralPath $ffprobeExe -Destination (Join-Path $ffmpegBin "ffprobe.exe") -Force
    $ffmpegExe = Join-Path $ffmpegBin "ffmpeg.exe"
    $ffprobeExe = Join-Path $ffmpegBin "ffprobe.exe"
  }
  Write-Ok "ffmpeg: $ffmpegExe"

  Write-Step "4/5 创建缓存目录并写入 application-local.yml"
  foreach ($d in @(
      (Join-Path $UploadRoot "upload"),
      (Join-Path $UploadRoot "cache\thumb"),
      (Join-Path $UploadRoot "cache\proxy"),
      (Join-Path $UploadRoot "cache\splat\jobs")
    )) {
    Ensure-Dir $d
  }
  $splatPath = Join-Path $UploadRoot "cache\splat"

  $resourcesDir = Join-Path $deployRoot "resources"
  Ensure-Dir $resourcesDir
  $localYml = Join-Path $resourcesDir "application-local.yml"
  $exampleYml = Join-Path $resourcesDir "application-local.yml.example"
  if (-not (Test-Path -LiteralPath $localYml)) {
    if (Test-Path -LiteralPath $exampleYml) {
      Copy-Item -LiteralPath $exampleYml -Destination $localYml -Force
      Write-Warn "已从 example 生成 application-local.yml（请稍后自行填入高德/通义等 Key）"
    } else {
      $ur = ($UploadRoot -replace '\\', '/')
      @"
album:
  uploadPath: $ur/upload
  thumbPath: $ur/cache/thumb
  proxyPath: $ur/cache/proxy
  splatPath: $ur/cache/splat
  localRoot: $ur
"@ | Set-Content -LiteralPath $localYml -Encoding UTF8
      Write-Warn "已新建精简 application-local.yml"
    }
  }

  Ensure-SplatConfig -YmlPath $localYml `
    -PipelineScript $workerDest `
    -ColmapPath $colmapExe `
    -BrushPath $brushExe `
    -FfmpegPath $ffmpegExe `
    -FfprobePath $ffprobeExe `
    -SplatPath $splatPath
  Write-Ok "已写入: $localYml"

  Write-Step "5/5 数据库表 biz_splat_job（可选）"
  $sqlFile = $null
  foreach ($c in @(
      (Join-Path $deployRoot "db\album_add_splat_job.sql"),
      (Find-UpFile $scriptDir "doc\db\album_add_splat_job.sql")
    )) {
    if ($c -and (Test-Path -LiteralPath $c)) { $sqlFile = $c; break }
  }
  if ($SkipSql) {
    Write-Warn "已跳过 SQL（-SkipSql）"
  } elseif (-not $sqlFile) {
    Write-Warn "未找到 album_add_splat_job.sql，请手工执行 doc/db/album_add_splat_job.sql"
  } else {
    $mysql = $null
    foreach ($c in @(
        "C:\Program Files\MySQL\MySQL Server 8.0\bin\mysql.exe",
        "C:\Program Files\MySQL\MySQL Server 5.7\bin\mysql.exe"
      )) {
      if (Test-Path -LiteralPath $c) { $mysql = $c; break }
    }
    if (-not $mysql) {
      $cmd = Get-Command mysql -ErrorAction SilentlyContinue
      if ($cmd) { $mysql = $cmd.Source }
    }
    if (-not $mysql) {
      Write-Warn "未找到 mysql 客户端。请手工执行: $sqlFile"
    } else {
      Write-Host "    使用: $mysql"
      Write-Host "    将导入: $sqlFile （库名 photo，账号 root）"
      $pwdSecure = Read-Host "MySQL root 密码（直接回车跳过 SQL）" -AsSecureString
      $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($pwdSecure)
      try {
        $pwd = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
      } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) | Out-Null
      }
      if ([string]::IsNullOrWhiteSpace($pwd)) {
        Write-Warn "已跳过 SQL"
      } else {
        $env:MYSQL_PWD = $pwd
        try {
          cmd /c "type `"$sqlFile`" | `"$mysql`" -uroot -h 127.0.0.1 --default-character-set=utf8mb4"
          if ($LASTEXITCODE -eq 0) { Write-Ok "SQL 已执行" } else { Write-Warn "SQL 可能失败，请手工导入 $sqlFile" }
        } finally {
          Remove-Item Env:MYSQL_PWD -ErrorAction SilentlyContinue
        }
      }
    }
  }

  Write-Host ""
  Write-Host "========================================" -ForegroundColor Green
  Write-Host " 3D 工具安装完成" -ForegroundColor Green
  Write-Host "========================================" -ForegroundColor Green
  Write-Host "COLMAP : $colmapExe"
  Write-Host "Brush  : $brushExe"
  Write-Host "ffmpeg : $ffmpegExe"
  Write-Host "Worker : $workerDest"
  Write-Host "Config : $localYml"
  Write-Host ""
  Write-Host "下一步：重启 bin\start.bat，打开相册视频 → 3D → 开始重建"
  Write-Host ""
  if (-not $NoPause) { Read-Host "按 Enter 退出" }
  exit 0
}
catch {
  Write-Fail $_.Exception.Message
  if (-not $NoPause) { Read-Host "按 Enter 退出" }
  exit 1
}
