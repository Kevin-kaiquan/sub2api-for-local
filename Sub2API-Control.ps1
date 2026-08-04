param(
  [ValidateSet("Menu", "Start", "Stop", "Restart", "Status", "Open", "Update", "Quota")]
  [string]$Action = "Menu"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$StartScript = Join-Path $Root "start-sub2api.ps1"
$StopScript = Join-Path $Root "stop-sub2api.ps1"
$StatusScript = Join-Path $Root "status-sub2api.ps1"
$UpdateScript = Join-Path $Root "update-sub2api.ps1"
$SecretsFile = Join-Path $Root "config\local-secrets.ps1"
$ProxyScript = Join-Path $Root "start-mihomo-proxy.ps1"
$AdminUrl = "http://127.0.0.1:18080"
$ProxyPort = 17890

function Test-Admin {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = [Security.Principal.WindowsPrincipal]::new($identity)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-SubscriptionProxy {
  $conn = Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $ProxyPort -ErrorAction SilentlyContinue
  return $null -ne $conn
}

function Invoke-Start {
  # Bring up the subscription proxy (Mihomo) first so Sub2API's upstream traffic
  # has a route. If it is missing/misconfigured, do not silently go direct.
  if (-not (Test-SubscriptionProxy)) {
    if (Test-Path -LiteralPath $ProxyScript) {
      Write-Host "Starting subscription proxy on 127.0.0.1:$ProxyPort ..." -ForegroundColor Cyan
      & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ProxyScript -Port $ProxyPort
    }
  }
  if (-not (Test-SubscriptionProxy)) {
    Write-Host "Subscription proxy is not listening on 127.0.0.1:$ProxyPort." -ForegroundColor Red
    Write-Host "Run install-sub2api.ps1 to configure it, otherwise Sub2API upstream access will fail." -ForegroundColor Yellow
    return
  }
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $StartScript
}

function Invoke-Stop {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $StopScript
}

function Invoke-Status {
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $StatusScript
  Write-Host ""
  if (Test-SubscriptionProxy) {
    Write-Host "Subscription proxy: http://127.0.0.1:$ProxyPort is listening" -ForegroundColor Green
  } else {
    Write-Host "Subscription proxy: http://127.0.0.1:$ProxyPort is NOT listening" -ForegroundColor Red
  }
  Write-Host "Sub2API outbound proxy env: HTTP_PROXY/HTTPS_PROXY/ALL_PROXY -> http://127.0.0.1:$ProxyPort"
}

function Invoke-Open {
  Start-Process $AdminUrl
}

function Invoke-Update {
  if (-not (Test-Path $UpdateScript)) {
    Write-Host "Missing update script: $UpdateScript" -ForegroundColor Red
    return
  }

  Write-Host "Updating Sub2API to the latest GitHub release..." -ForegroundColor Cyan
  Write-Host "The updater will stop Sub2API, back up dist, replace the executable, then restart it."
  if (Test-Admin) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $UpdateScript -Version latest
  } else {
    Start-Process `
      -FilePath powershell.exe `
      -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $UpdateScript, "-Version", "latest") `
      -Verb RunAs `
      -Wait
  }
}

function Get-Sub2ApiAdminToken {
  if (-not (Test-Path -LiteralPath $SecretsFile)) {
    throw "Missing local credentials file: $SecretsFile"
  }

  . $SecretsFile
  $body = @{
    email = $Sub2ApiAdminEmail
    password = $Sub2ApiAdminPassword
  } | ConvertTo-Json
  $response = Invoke-RestMethod `
    -Method Post `
    -Uri "$AdminUrl/api/v1/auth/login" `
    -ContentType "application/json" `
    -Body $body
  $token = $response.data.access_token
  if ([string]::IsNullOrWhiteSpace($token)) {
    throw "Sub2API admin login did not return an access token"
  }
  return $token
}

function Format-UsagePercent($window) {
  if ($null -eq $window -or $null -eq $window.utilization) {
    return "n/a"
  }
  return ("{0:0.0}%" -f [double]$window.utilization)
}

function Invoke-Quota {
  try {
    $token = Get-Sub2ApiAdminToken
    $headers = @{ Authorization = "Bearer $token" }
    $accounts = (Invoke-RestMethod `
      -Method Get `
      -Uri "$AdminUrl/api/v1/admin/accounts?page=1&page_size=100&lite=true" `
      -Headers $headers).data.items

    Write-Host ""
    Write-Host "Sub2API Account Usage Windows" -ForegroundColor Cyan
    if (-not $accounts -or $accounts.Count -eq 0) {
      Write-Host "No accounts found."
      return
    }

    foreach ($account in @($accounts)) {
      try {
        $usage = (Invoke-RestMethod `
          -Method Get `
          -Uri "$AdminUrl/api/v1/admin/accounts/$($account.id)/usage?source=active&force=true" `
          -Headers $headers).data
        $fiveHour = Format-UsagePercent $usage.five_hour
        $sevenDay = Format-UsagePercent $usage.seven_day
        Write-Host ("- {0} [id {1}] 5h={2} 7d={3}" -f `
          $account.name, $account.id, $fiveHour, $sevenDay)
      } catch {
        Write-Host ("- {0} [id {1}] 5h=n/a 7d=n/a (query failed)" -f `
          $account.name, $account.id) -ForegroundColor Yellow
      }
    }
  } catch {
    Write-Host "Account usage query failed: $($_.Exception.Message)" -ForegroundColor Red
  }
}

function Invoke-Action([string]$SelectedAction) {
  switch ($SelectedAction) {
    "Start" { Invoke-Start }
    "Stop" { Invoke-Stop }
    "Restart" {
      Invoke-Stop
      Start-Sleep -Seconds 2
      Invoke-Start
    }
    "Status" { Invoke-Status }
    "Open" { Invoke-Open }
    "Update" { Invoke-Update }
    "Quota" { Invoke-Quota }
  }
}

if (-not (Test-Admin)) {
  Write-Host "This control script should be launched through the desktop shortcut so it can request administrator permission." -ForegroundColor Yellow
}

if ($Action -ne "Menu") {
  Invoke-Action $Action
  return
}

while ($true) {
  Clear-Host
  Write-Host "Sub2API Local Control" -ForegroundColor Cyan
  Write-Host "Root: $Root"
  Write-Host "Admin URL: $AdminUrl"
  Write-Host "Outbound proxy: http://127.0.0.1:$ProxyPort"
  Write-Host ""
  Write-Host "1. Start"
  Write-Host "2. Stop"
  Write-Host "3. Restart"
  Write-Host "4. Status"
  Write-Host "5. Open Admin UI"
  Write-Host "6. Update Sub2API"
  Write-Host "7. Check account usage"
  Write-Host "0. Exit"
  Write-Host ""
  $choice = Read-Host "Choose"
  switch ($choice) {
    "1" { Invoke-Start; Pause }
    "2" { Invoke-Stop; Pause }
    "3" { Invoke-Action "Restart"; Pause }
    "4" { Invoke-Status; Pause }
    "5" { Invoke-Open; Pause }
    "6" { Invoke-Update; Pause }
    "7" { Invoke-Quota; Pause }
    "0" { exit 0 }
    default { Write-Host "Invalid choice"; Pause }
  }
}
