$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Config = Join-Path $Root "config"
$CredentialsFile = Join-Path $Config "credentials.txt"

$ports = 18080, 55432, 56379
Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
  Where-Object { $_.LocalPort -in $ports } |
  Select-Object LocalAddress, LocalPort, OwningProcess |
  Sort-Object LocalPort |
  Format-Table -AutoSize

if (Test-Path $CredentialsFile) {
  Write-Host ""
  Write-Host "Credentials: $CredentialsFile"
}
Write-Host "Admin URL: http://127.0.0.1:18080"
Write-Host "API Base URL: http://127.0.0.1:18080/v1"
