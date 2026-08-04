param(
  [switch]$Quiet,
  [switch]$Foreground,
  [int]$Port = 17890
)

# Starts a local Mihomo proxy built from the user's VPN subscription link.
# Sub2API points HTTP_PROXY/HTTPS_PROXY/ALL_PROXY at 127.0.0.1:$Port so all of
# its upstream traffic goes through the subscription nodes.

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Runtime = Join-Path $Root "runtime\mihomo"
$RunDir = Join-Path $Root "run"
$LogsDir = Join-Path $Root "logs"
$Config = Join-Path $Root "config\mihomo-sub2api.yaml"
$Mihomo = Join-Path $Runtime "mihomo.exe"
$StdoutFile = Join-Path $LogsDir "mihomo.out.log"
$StderrFile = Join-Path $LogsDir "mihomo.err.log"
$PidFile = Join-Path $RunDir "mihomo.pid"

foreach ($dir in @($Runtime, $RunDir, $LogsDir, (Split-Path -Parent $Config))) {
  if (-not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
  }
}

if (-not (Test-Path -LiteralPath $Mihomo)) {
  throw "Missing Mihomo executable: $Mihomo. Run install-sub2api.ps1 first."
}
if (-not (Test-Path -LiteralPath $Config)) {
  throw "Missing Mihomo config: $Config. Run install-sub2api.ps1 and provide a subscription link."
}

function Wait-TcpPort([string]$HostName, [int]$Port, [int]$TimeoutSeconds = 20) {
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    if (Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $Port -ErrorAction SilentlyContinue) {
      return $true
    }
    Start-Sleep -Milliseconds 400
  }
  return $false
}

# Validate the generated config before (re)starting.
& $Mihomo -t -d $Runtime -f $Config | Out-Null
if ($LASTEXITCODE -ne 0) {
  throw "Generated Mihomo configuration is invalid: $Config"
}

$existing = Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $Port -ErrorAction SilentlyContinue
if ($existing) {
  if (-not $Quiet) {
    Write-Host "Mihomo proxy already listening on 127.0.0.1:$Port"
  }
  return
}

if ($Foreground) {
  & $Mihomo -d $Runtime -f $Config
  return
}

$process = Start-Process `
  -FilePath $Mihomo `
  -ArgumentList @("-d", $Runtime, "-f", $Config) `
  -WorkingDirectory $Runtime `
  -RedirectStandardOutput $StdoutFile `
  -RedirectStandardError $StderrFile `
  -WindowStyle Hidden `
  -PassThru
$process.Id | Set-Content -LiteralPath $PidFile -Encoding ASCII

if (-not (Wait-TcpPort "127.0.0.1" $Port 20)) {
  $errorText = Get-Content -LiteralPath $StderrFile -Raw -ErrorAction SilentlyContinue
  throw "Mihomo proxy failed to start on 127.0.0.1:$Port. $errorText"
}

if (-not $Quiet) {
  Write-Host "Mihomo proxy started: http://127.0.0.1:$Port (from subscription)"
}
