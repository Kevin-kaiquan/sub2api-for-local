param(
  [string]$Version = "latest"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Logs = Join-Path $Root "logs"
$Downloads = Join-Path $Root "downloads"
$Dist = Join-Path $Root "dist"
$BackupRoot = Join-Path $Root "backups"
$StartScript = Join-Path $Root "start-sub2api.ps1"
$StopScript = Join-Path $Root "stop-sub2api.ps1"
$ProxyPort = 17890
$ServicePorts = 18080, 55432, 56379

New-Item -ItemType Directory -Force -Path $Logs, $Downloads, $BackupRoot | Out-Null
$TranscriptPath = Join-Path $Logs ("update-sub2api-{0}.log" -f (Get-Date -Format "yyyyMMdd-HHmmss"))
Start-Transcript -Path $TranscriptPath -Force | Out-Null

function Test-Admin {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = [Security.Principal.WindowsPrincipal]::new($identity)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Stop-PortProcess([int]$Port) {
  $listeners = Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $Port -ErrorAction SilentlyContinue
  foreach ($listener in $listeners) {
    $pidValue = $listener.OwningProcess
    if (-not $pidValue) { continue }
    $proc = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
    if ($proc) {
      Write-Host "Stopping PID=$pidValue on 127.0.0.1:$Port ($($proc.ProcessName))"
      Stop-Process -Id $pidValue -Force -ErrorAction SilentlyContinue
    }
  }
}

try {
  if (-not (Test-Admin)) {
    throw "This update script must run as administrator."
  }

  if ([string]::IsNullOrWhiteSpace($Version) -or $Version -eq "latest") {
    $latest = Invoke-RestMethod `
      -Headers @{ "User-Agent" = "CodexLocalUpdater" } `
      -Uri "https://api.github.com/repos/Wei-Shaw/sub2api/releases/latest"
    $Version = $latest.tag_name
  } elseif (-not $Version.StartsWith("v")) {
    $Version = "v$Version"
  }

  $releaseVersion = $Version.TrimStart("v")
  $assetName = "sub2api_{0}_windows_amd64.zip" -f $releaseVersion
  $zipPath = Join-Path $Downloads $assetName
  $extractDir = Join-Path $Downloads ("sub2api-{0}-windows-amd64" -f $Version)
  $downloadUrl = "https://github.com/Wei-Shaw/sub2api/releases/download/{0}/{1}" -f $Version, $assetName
  $checksumUrl = "https://github.com/Wei-Shaw/sub2api/releases/download/{0}/checksums.txt" -f $Version
  $checksumPath = Join-Path $Downloads ("checksums-{0}.txt" -f $Version)

  Write-Host "Updating Sub2API to $Version"
  Write-Host "Root: $Root"

  Invoke-WebRequest -UseBasicParsing -Headers @{ "User-Agent" = "CodexLocalUpdater" } -Uri $downloadUrl -OutFile $zipPath
  Invoke-WebRequest -UseBasicParsing -Headers @{ "User-Agent" = "CodexLocalUpdater" } -Uri $checksumUrl -OutFile $checksumPath

  $expectedLine = Get-Content -LiteralPath $checksumPath | Where-Object { $_ -match [regex]::Escape($assetName) } | Select-Object -First 1
  if (-not $expectedLine) {
    throw "No checksum found for $assetName."
  }
  $expectedHash = ($expectedLine -split "\s+")[0].ToUpperInvariant()
  $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToUpperInvariant()
  if ($actualHash -ne $expectedHash) {
    throw "Checksum mismatch for $assetName. Expected $expectedHash, got $actualHash."
  }
  Write-Host "Checksum OK: $actualHash"

  if (Test-Path $extractDir) {
    Remove-Item -LiteralPath $extractDir -Recurse -Force
  }
  New-Item -ItemType Directory -Force -Path $extractDir | Out-Null
  Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force

  $newExe = Join-Path $extractDir "sub2api.exe"
  if (-not (Test-Path $newExe)) {
    throw "Downloaded package does not contain sub2api.exe."
  }
  & $newExe --version

  if (Test-Path $StopScript) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $StopScript
  }
  Start-Sleep -Seconds 2
  foreach ($port in $ServicePorts) {
    Stop-PortProcess $port
  }
  Start-Sleep -Seconds 2

  $backupDir = Join-Path $BackupRoot ("dist-pre-{0}-{1}" -f $Version, (Get-Date -Format "yyyyMMdd-HHmmss"))
  if (Test-Path $Dist) {
    Copy-Item -LiteralPath $Dist -Destination $backupDir -Recurse -Force
    Write-Host "Backup created: $backupDir"
  } else {
    New-Item -ItemType Directory -Force -Path $Dist | Out-Null
  }

  Copy-Item -Path (Join-Path $extractDir "*") -Destination $Dist -Recurse -Force
  $installedExe = Join-Path $Dist "sub2api.exe"
  & $installedExe --version

  if (-not (Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $ProxyPort -ErrorAction SilentlyContinue)) {
    Write-Host "Warning: v2rayN HTTP proxy is not listening on 127.0.0.1:$ProxyPort." -ForegroundColor Yellow
  }

  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $StartScript
  Start-Sleep -Seconds 5

  $ports = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalPort -in $ServicePorts } |
    Select-Object LocalAddress, LocalPort, OwningProcess |
    Sort-Object LocalPort
  $ports | Format-Table -AutoSize

  $health = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:18080" -TimeoutSec 15
  Write-Host "Admin UI HTTP status: $($health.StatusCode)"
  Write-Host "Sub2API update completed."
  Write-Host "Log: $TranscriptPath"
} finally {
  Stop-Transcript | Out-Null
}
