<#
.SYNOPSIS
  One-shot installer that helps a beginner pull Sub2API from GitHub, install a
  self-contained local stack (PostgreSQL + Redis + the sub2api app), wire an
  outbound proxy from a VPN subscription link, and start everything.

.DESCRIPTION
  The script is interactive by default. It will:
    1. Ask where to install (存放項目的具體地址) - you type the folder.
    2. Clone/pull https://github.com/Wei-Shaw/sub2api.git into <install>\sub2api.
    3. Download the matching sub2api release binary (checksum-verified) into <install>\dist.
    4. Provision PostgreSQL, Redis and Mihomo runtimes into <install>\runtime
       (copied from an existing runtime if available, otherwise downloaded).
    5. Ask for a VPN 訂閱鏈接 (any link your VPN manager - v2rayN / Clash /
       Mihomo - accepts) and auto-parse it into a local Mihomo proxy that
       Sub2API routes all upstream traffic through.
    6. Generate local secrets + credentials and start the whole stack.

  Re-running is safe: existing steps are detected and skipped.

.PARAMETER InstallDir
  Where to install. If omitted you are prompted. Example: E:\sub2api-local

.PARAMETER Subscription
  VPN subscription link / base64 blob / path to a Clash YAML file. If omitted
  you are prompted.

.PARAMETER RuntimeSource
  A folder that already contains runtime\postgresql-17.5, runtime\redis-8.8.0
  and a mihomo.exe to copy from (avoids large downloads). Defaults to the folder
  this script lives in.

.PARAMETER ProxyPort
  Local port the subscription proxy listens on. Default 17890.

.PARAMETER SkipStart
  Provision everything but do not start the stack at the end.

.EXAMPLE
  Set-ExecutionPolicy -Scope Process Bypass
  .\install-sub2api.ps1
#>
param(
  [string]$InstallDir,
  [string]$Subscription,
  [string]$RuntimeSource = (Split-Path -Parent $MyInvocation.MyCommand.Path),
  [int]$ProxyPort = 17890,
  [switch]$SkipStart
)

$ErrorActionPreference = "Stop"
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoUrl = "https://github.com/Wei-Shaw/sub2api.git"
$ReleaseApi = "https://api.github.com/repos/Wei-Shaw/sub2api/releases/latest"
$GhHeaders = @{ "User-Agent" = "sub2api-installer" }

function Write-Step([string]$Message) {
  Write-Host ""
  Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Info([string]$Message) {
  Write-Host "    $Message" -ForegroundColor Gray
}

function Write-Warn([string]$Message) {
  Write-Host "    ! $Message" -ForegroundColor Yellow
}

function Test-CommandExists([string]$Name) {
  return $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

function Resolve-Python {
  foreach ($candidate in @("python.exe", "python3.exe", "python")) {
    $cmd = Get-Command $candidate -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
  }
  # Common fallback install locations (Anaconda / python.org) in case python is
  # installed but not on PATH. Adjust or add your own path if needed.
  $fallbacks = @(
    "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe",
    "$env:LOCALAPPDATA\Programs\Python\Python311\python.exe",
    "$env:USERPROFILE\anaconda3\python.exe",
    "$env:USERPROFILE\miniconda3\python.exe",
    "C:\Python312\python.exe"
  )
  foreach ($path in $fallbacks) {
    if ($path -and (Test-Path -LiteralPath $path)) { return $path }
  }
  return $null
}

function New-HexSecret([int]$Bytes = 32) {
  $buf = [byte[]]::new($Bytes)
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($buf) } finally { $rng.Dispose() }
  return ([BitConverter]::ToString($buf) -replace "-", "").ToLowerInvariant()
}

# ---------------------------------------------------------------------------
# 0. Preconditions
# ---------------------------------------------------------------------------
Write-Step "Checking prerequisites"

if (-not (Test-CommandExists "git")) {
  throw "git is not installed or not on PATH. Install Git for Windows from https://git-scm.com/download/win and re-run."
}
Write-Info "git: $((git --version) 2>&1)"

$python = Resolve-Python
if (-not $python) {
  throw "Python 3 is required (for subscription parsing). Install it from https://www.python.org/downloads/ and re-run."
}
Write-Info "python: $python"

# Ensure PyYAML is available for the subscription parser.
& $python -c "import yaml" 2>$null
if ($LASTEXITCODE -ne 0) {
  Write-Info "Installing PyYAML..."
  & $python -m pip install --quiet pyyaml
  if ($LASTEXITCODE -ne 0) {
    throw "Failed to install PyYAML. Run: $python -m pip install pyyaml"
  }
}
Write-Info "PyYAML: OK"

# ---------------------------------------------------------------------------
# 1. Install directory (存放項目的具體地址要求用戶輸入)
# ---------------------------------------------------------------------------
Write-Step "Choose install location"

if (-not $InstallDir) {
  $default = "E:\sub2api-local"
  $answer = Read-Host "Enter the folder to install Sub2API into [$default]"
  if ([string]::IsNullOrWhiteSpace($answer)) { $answer = $default }
  $InstallDir = $answer
}
$InstallDir = [System.IO.Path]::GetFullPath($InstallDir)
Write-Info "Install directory: $InstallDir"

$Dirs = @{
  Root     = $InstallDir
  Dist     = (Join-Path $InstallDir "dist")
  Data     = (Join-Path $InstallDir "data")
  Config   = (Join-Path $InstallDir "config")
  Logs     = (Join-Path $InstallDir "logs")
  Run      = (Join-Path $InstallDir "run")
  Runtime  = (Join-Path $InstallDir "runtime")
  Tools    = (Join-Path $InstallDir "tools")
  Downloads= (Join-Path $InstallDir "downloads")
}
foreach ($d in $Dirs.Values) {
  if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

# ---------------------------------------------------------------------------
# 2. Clone / pull the GitHub source
# ---------------------------------------------------------------------------
Write-Step "Fetching Sub2API source from GitHub"

$SourceDir = Join-Path $InstallDir "sub2api"
if (Test-Path -LiteralPath (Join-Path $SourceDir ".git")) {
  Write-Info "Repository already present, pulling latest..."
  git -C $SourceDir pull --ff-only
} else {
  Write-Info "Cloning $RepoUrl ..."
  git clone --depth 1 $RepoUrl $SourceDir
}

# ---------------------------------------------------------------------------
# 3. Download the release binary (checksum-verified)
# ---------------------------------------------------------------------------
Write-Step "Installing the Sub2API application binary"

$SubExe = Join-Path $Dirs.Dist "sub2api.exe"
if (Test-Path -LiteralPath $SubExe) {
  Write-Info "sub2api.exe already installed, skipping download."
} else {
  Write-Info "Resolving latest release tag..."
  $latest = Invoke-RestMethod -Headers $GhHeaders -Uri $ReleaseApi
  $version = $latest.tag_name
  $releaseVersion = $version.TrimStart("v")
  $assetName = "sub2api_{0}_windows_amd64.zip" -f $releaseVersion
  $zipPath = Join-Path $Dirs.Downloads $assetName
  $checksumPath = Join-Path $Dirs.Downloads ("checksums-{0}.txt" -f $version)
  $downloadUrl = "https://github.com/Wei-Shaw/sub2api/releases/download/{0}/{1}" -f $version, $assetName
  $checksumUrl = "https://github.com/Wei-Shaw/sub2api/releases/download/{0}/checksums.txt" -f $version

  Write-Info "Downloading $assetName ($version)..."
  Invoke-WebRequest -UseBasicParsing -Headers $GhHeaders -Uri $downloadUrl -OutFile $zipPath
  Invoke-WebRequest -UseBasicParsing -Headers $GhHeaders -Uri $checksumUrl -OutFile $checksumPath

  $expectedLine = Get-Content -LiteralPath $checksumPath | Where-Object { $_ -match [regex]::Escape($assetName) } | Select-Object -First 1
  if (-not $expectedLine) { throw "No checksum entry found for $assetName" }
  $expectedHash = ($expectedLine -split "\s+")[0].ToUpperInvariant()
  $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToUpperInvariant()
  if ($actualHash -ne $expectedHash) {
    throw "Checksum mismatch for $assetName. Expected $expectedHash, got $actualHash."
  }
  Write-Info "Checksum OK: $actualHash"

  $extractDir = Join-Path $Dirs.Downloads ("sub2api-{0}-windows-amd64" -f $version)
  if (Test-Path -LiteralPath $extractDir) { Remove-Item -LiteralPath $extractDir -Recurse -Force }
  Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force
  $newExe = Join-Path $extractDir "sub2api.exe"
  if (-not (Test-Path -LiteralPath $newExe)) { throw "Downloaded package has no sub2api.exe" }
  Copy-Item -Path (Join-Path $extractDir "*") -Destination $Dirs.Dist -Recurse -Force
  Write-Info "Installed sub2api.exe -> $($Dirs.Dist)"
}

# ---------------------------------------------------------------------------
# 4. Provision runtimes: PostgreSQL, Redis, Mihomo
# ---------------------------------------------------------------------------
Write-Step "Provisioning local runtimes (PostgreSQL / Redis / Mihomo)"

function Copy-RuntimeTree([string]$RelativePath, [string]$Label) {
  $dest = Join-Path $Dirs.Runtime $RelativePath
  if (Test-Path -LiteralPath $dest) {
    Write-Info "$Label already present, skipping."
    return $true
  }
  $src = Join-Path $RuntimeSource (Join-Path "runtime" $RelativePath)
  if (Test-Path -LiteralPath $src) {
    Write-Info "Copying $Label from $src ..."
    Copy-Item -LiteralPath $src -Destination $dest -Recurse -Force
    return $true
  }
  return $false
}

$pgOk = Copy-RuntimeTree "postgresql-17.5" "PostgreSQL runtime"
$redisOk = Copy-RuntimeTree "redis-8.8.0" "Redis runtime"

if (-not $pgOk) {
  Write-Warn "PostgreSQL runtime not found under $RuntimeSource\runtime\postgresql-17.5."
  Write-Warn "Download the Windows binaries zip from https://www.enterprisedb.com/download-postgresql-binaries"
  Write-Warn "and extract it so that $($Dirs.Runtime)\postgresql-17.5\pgsql\bin\postgres.exe exists, then re-run."
  throw "Missing PostgreSQL runtime."
}
if (-not $redisOk) {
  Write-Warn "Redis runtime not found under $RuntimeSource\runtime\redis-8.8.0."
  Write-Warn "Download a Windows Redis build (e.g. Redis-8.8.0-Windows-x64-msys2.zip) and extract it so that"
  Write-Warn "$($Dirs.Runtime)\redis-8.8.0\redis-server.exe exists, then re-run."
  throw "Missing Redis runtime."
}

# Mihomo: copy an existing mihomo.exe if present, otherwise download it.
$MihomoDir = Join-Path $Dirs.Runtime "mihomo"
$MihomoExe = Join-Path $MihomoDir "mihomo.exe"
if (-not (Test-Path -LiteralPath $MihomoExe)) {
  New-Item -ItemType Directory -Force -Path $MihomoDir | Out-Null
  $existingMihomo = Get-ChildItem -Path (Join-Path $RuntimeSource "runtime") -Filter "mihomo.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($existingMihomo) {
    Write-Info "Copying Mihomo from $($existingMihomo.FullName) ..."
    Copy-Item -LiteralPath $existingMihomo.FullName -Destination $MihomoExe -Force
  } else {
    Write-Info "Downloading latest Mihomo (windows amd64 compatible)..."
    $mihomoRelease = Invoke-RestMethod -Headers $GhHeaders -Uri "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest"
    $asset = $mihomoRelease.assets |
      Where-Object { $_.name -match "windows-amd64-compatible" -and $_.name -match "\.zip$" -and $_.name -notmatch "go\d" } |
      Select-Object -First 1
    if (-not $asset) {
      $asset = $mihomoRelease.assets | Where-Object { $_.name -match "windows-amd64.*\.zip$" } | Select-Object -First 1
    }
    if (-not $asset) { throw "Could not find a Mihomo windows amd64 asset in the latest release." }
    $mihomoZip = Join-Path $Dirs.Downloads $asset.name
    Invoke-WebRequest -UseBasicParsing -Headers $GhHeaders -Uri $asset.browser_download_url -OutFile $mihomoZip
    $mihomoExtract = Join-Path $Dirs.Downloads "mihomo-extract"
    if (Test-Path -LiteralPath $mihomoExtract) { Remove-Item -LiteralPath $mihomoExtract -Recurse -Force }
    Expand-Archive -LiteralPath $mihomoZip -DestinationPath $mihomoExtract -Force
    $found = Get-ChildItem -Path $mihomoExtract -Filter "mihomo*.exe" -Recurse | Select-Object -First 1
    if (-not $found) { throw "Downloaded Mihomo archive contained no executable." }
    Copy-Item -LiteralPath $found.FullName -Destination $MihomoExe -Force
  }
  Write-Info "Mihomo installed -> $MihomoExe"
} else {
  Write-Info "Mihomo already present, skipping."
}

# ---------------------------------------------------------------------------
# 5. Copy helper scripts + tools into the install dir
# ---------------------------------------------------------------------------
Write-Step "Installing helper scripts"

$HelperScripts = @(
  "start-sub2api.ps1", "stop-sub2api.ps1", "status-sub2api.ps1",
  "update-sub2api.ps1", "Sub2API-Control.ps1", "start-mihomo-proxy.ps1"
)
foreach ($s in $HelperScripts) {
  $src = Join-Path $ScriptRoot $s
  $dst = Join-Path $InstallDir $s
  if ((Test-Path -LiteralPath $src) -and ($src -ne $dst)) {
    Copy-Item -LiteralPath $src -Destination $dst -Force
  }
}
$parserSrc = Join-Path $ScriptRoot "tools\build_mihomo_from_subscription.py"
$parserDst = Join-Path $Dirs.Tools "build_mihomo_from_subscription.py"
if ((Test-Path -LiteralPath $parserSrc) -and ($parserSrc -ne $parserDst)) {
  Copy-Item -LiteralPath $parserSrc -Destination $parserDst -Force
}
if (-not (Test-Path -LiteralPath $parserDst)) {
  throw "Subscription parser missing: expected $parserSrc"
}

# ---------------------------------------------------------------------------
# 6. VPN subscription -> local Mihomo proxy (訂閱鏈接自動解析)
# ---------------------------------------------------------------------------
Write-Step "Configuring the outbound proxy from your VPN subscription"

if (-not $Subscription) {
  Write-Host "    Paste the subscription link your VPN manager (v2rayN / Clash / Mihomo) uses." -ForegroundColor Gray
  Write-Host "    It can be an https link, a base64 blob, or a path to a Clash .yaml file." -ForegroundColor Gray
  $Subscription = Read-Host "Subscription link"
}
if ([string]::IsNullOrWhiteSpace($Subscription)) {
  throw "A subscription link is required to configure the outbound proxy."
}

$MihomoConfig = Join-Path $Dirs.Config "mihomo-sub2api.yaml"
Write-Info "Parsing subscription into $MihomoConfig ..."
$parseOut = & $python $parserDst --subscription $Subscription --output $MihomoConfig --port $ProxyPort --workdir $MihomoDir 2>&1
if ($LASTEXITCODE -ne 0) {
  Write-Host $parseOut -ForegroundColor Red
  throw "Failed to parse subscription into a Mihomo config."
}
Write-Info $parseOut

# Validate the generated config with mihomo itself.
& $MihomoExe -t -d $MihomoDir -f $MihomoConfig | Out-Null
if ($LASTEXITCODE -ne 0) {
  throw "The generated Mihomo config failed validation. Check $MihomoConfig"
}
Write-Info "Mihomo config validated."

# ---------------------------------------------------------------------------
# 7. Point the start script's proxy at our local Mihomo port + save secrets
# ---------------------------------------------------------------------------
Write-Step "Wiring Sub2API to the subscription proxy"

$StartScript = Join-Path $InstallDir "start-sub2api.ps1"
if (Test-Path -LiteralPath $StartScript) {
  $content = Get-Content -LiteralPath $StartScript -Raw
  $proxyUrl = "http://127.0.0.1:$ProxyPort"
  # Rewrite any hardcoded 1080x proxy port to our subscription proxy port.
  $updated = $content -replace 'http://127\.0\.0\.1:1080\d', $proxyUrl
  if ($updated -ne $content) {
    Set-Content -LiteralPath $StartScript -Value $updated -Encoding UTF8
    Write-Info "start-sub2api.ps1 outbound proxy set to $proxyUrl"
  } else {
    Write-Info "start-sub2api.ps1 already targets $proxyUrl (or uses a variable)."
  }
}

# Persist the subscription + proxy port so the updater/refresh can reuse them.
$SubMeta = Join-Path $Dirs.Config "subscription.json"
@{
  subscription = $Subscription
  proxy_port   = $ProxyPort
  updated_at   = (Get-Date).ToString("s")
} | ConvertTo-Json | Set-Content -LiteralPath $SubMeta -Encoding UTF8
Write-Info "Saved subscription metadata -> $SubMeta"

# ---------------------------------------------------------------------------
# 8. Start everything
# ---------------------------------------------------------------------------
if ($SkipStart) {
  Write-Step "Provisioning complete (start skipped)"
  Write-Host ""
  Write-Host "To start later:" -ForegroundColor Green
  Write-Host "    cd `"$InstallDir`""
  Write-Host "    .\start-mihomo-proxy.ps1 -Port $ProxyPort"
  Write-Host "    .\start-sub2api.ps1"
  return
}

Write-Step "Starting the subscription proxy"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir "start-mihomo-proxy.ps1") -Port $ProxyPort

Write-Step "Starting Sub2API (PostgreSQL + Redis + app)"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $StartScript

$CredentialsFile = Join-Path $Dirs.Config "credentials.txt"
Write-Host ""
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " Sub2API is installed and running." -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green
Write-Host " Admin UI    : http://127.0.0.1:18080"
Write-Host " API base    : http://127.0.0.1:18080/v1"
Write-Host " Proxy (sub) : http://127.0.0.1:$ProxyPort"
if (Test-Path -LiteralPath $CredentialsFile) {
  Write-Host " Credentials : $CredentialsFile"
}
Write-Host ""
Write-Host " Manage it any time with:  .\Sub2API-Control.ps1" -ForegroundColor Gray
Write-Host ""
