# Always rewrite pipelineScript / streetPipelineScript to this deploy package.
# Stale values like E:/相册网站-部署包/... or ./splat-worker/... will be replaced.
param(
  [string]$DeployRoot = ""
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($DeployRoot)) {
  $DeployRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
}

$yml = Join-Path $DeployRoot "resources\application-local.yml"
if (-not (Test-Path -LiteralPath $yml)) {
  Write-Host "[fix-local-paths] skip: no resources\application-local.yml"
  exit 0
}

$pipelineWin = Join-Path $DeployRoot "splat-worker\run_pipeline.ps1"
$streetWin = Join-Path $DeployRoot "splat-worker\run_pipeline_street.ps1"
$pipeline = $pipelineWin -replace '\\', '/'
$street = $streetWin -replace '\\', '/'

if (-not (Test-Path -LiteralPath $pipelineWin)) {
  Write-Host "[fix-local-paths] WARN: pipeline missing: $pipelineWin"
  exit 1
}

$raw = Get-Content -LiteralPath $yml -Raw -Encoding UTF8
if ($null -eq $raw) { $raw = "" }
$orig = $raw

function Set-YamlKey([string]$text, [string]$key, [string]$indent, [string]$value) {
  $line = "$indent$key`: $value"
  if ($text -match "(?m)^[ \t]*$key\s*:") {
    return [regex]::Replace($text, "(?m)^[ \t]*$key\s*:.*$", $line, 1)
  }
  if ($text -match "(?m)^([ \t]*splat\s*:)") {
    return [regex]::Replace($text, "(?m)^([ \t]*splat\s*:)\s*$", "`$1`r`n$line", 1)
  }
  return $text
}

$raw = Set-YamlKey $raw "pipelineScript" "    " $pipeline
Write-Host "[fix-local-paths] pipelineScript -> $pipeline"
if (Test-Path -LiteralPath $streetWin) {
  $raw = Set-YamlKey $raw "streetPipelineScript" "    " $street
  Write-Host "[fix-local-paths] streetPipelineScript -> $street"
}

foreach ($k in @("ffprobePath", "ffmpegPath", "splatPath", "uploadPath", "thumbPath", "proxyPath", "localRoot")) {
  $raw = [regex]::Replace($raw, "(?m)^($k\s*:.*)$", "  `$1")
}

if ($raw -ne $orig) {
  $utf8 = New-Object System.Text.UTF8Encoding $false
  [System.IO.File]::WriteAllText($yml, $raw, $utf8)
  Write-Host "[fix-local-paths] updated resources\application-local.yml"
} else {
  Write-Host "[fix-local-paths] ok"
}
