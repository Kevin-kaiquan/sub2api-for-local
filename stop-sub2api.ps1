$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Runtime = Join-Path $Root "runtime"
$Data = Join-Path $Root "data"
$Config = Join-Path $Root "config"
$Run = Join-Path $Root "run"
$PgHome = Join-Path $Runtime "postgresql-17.5\pgsql"
$PgData = Join-Path $Data "postgres"
$SecretsFile = Join-Path $Config "local-secrets.ps1"

if (Test-Path $SecretsFile) {
  . $SecretsFile
}

$subPidFile = Join-Path $Run "sub2api.pid"
if (Test-Path $subPidFile) {
  $pidValue = [int](Get-Content $subPidFile -Raw)
  Stop-Process -Id $pidValue -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $subPidFile -Force -ErrorAction SilentlyContinue
}

if (Test-Path (Join-Path $Runtime "redis-8.8.0\redis-cli.exe")) {
  & (Join-Path $Runtime "redis-8.8.0\redis-cli.exe") -h 127.0.0.1 -p 56379 -a $Sub2ApiRedisPassword shutdown 2>$null
}
$redisPidFile = Join-Path $Run "redis.pid"
if (Test-Path $redisPidFile) {
  $redisPid = [int](Get-Content $redisPidFile -Raw)
  Stop-Process -Id $redisPid -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $redisPidFile -Force -ErrorAction SilentlyContinue
}

if (Test-Path (Join-Path $PgHome "bin\pg_ctl.exe")) {
  & (Join-Path $PgHome "bin\pg_ctl.exe") -D $PgData stop -m fast
}

Write-Host "Sub2API local stack stopped."
