param(
  [switch]$Foreground
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Runtime = Join-Path $Root "runtime"
$Data = Join-Path $Root "data"
$Config = Join-Path $Root "config"
$Logs = Join-Path $Root "logs"
$Run = Join-Path $Root "run"

$PgHome = Join-Path $Runtime "postgresql-17.5\pgsql"
$PgData = Join-Path $Data "postgres"
$RedisHome = Join-Path $Runtime "redis-8.8.0"
$RedisData = Join-Path $Data "redis"
$SubData = Join-Path $Data "sub2api"
$SubExe = Join-Path $Root "dist\sub2api.exe"
$SecretsFile = Join-Path $Config "local-secrets.ps1"
$CredentialsFile = Join-Path $Config "credentials.txt"

foreach ($dir in @($Data, $Config, $Logs, $Run, $PgData, $RedisData, $SubData)) {
  if (-not (Test-Path $dir)) {
    New-Item -ItemType Directory -Path $dir | Out-Null
  }
}

function New-HexSecret([int]$Bytes = 32) {
  $buf = [byte[]]::new($Bytes)
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try {
    $rng.GetBytes($buf)
  } finally {
    $rng.Dispose()
  }
  return ([BitConverter]::ToString($buf) -replace "-", "").ToLowerInvariant()
}

if (-not (Test-Path $SecretsFile)) {
  $postgresPassword = New-HexSecret 24
  $redisPassword = New-HexSecret 24
  $jwtSecret = New-HexSecret 32
  $totpEncryptionKey = New-HexSecret 32
  $adminPassword = New-HexSecret 12
  @"
`$Sub2ApiPostgresUser = "sub2api"
`$Sub2ApiPostgresPassword = "$postgresPassword"
`$Sub2ApiRedisPassword = "$redisPassword"
`$Sub2ApiJwtSecret = "$jwtSecret"
`$Sub2ApiTotpEncryptionKey = "$totpEncryptionKey"
`$Sub2ApiAdminEmail = "admin@sub2api.local"
`$Sub2ApiAdminPassword = "$adminPassword"
"@ | Set-Content -LiteralPath $SecretsFile -Encoding UTF8
  @"
Sub2API local credentials

Admin URL: http://127.0.0.1:18080
Admin email: admin@sub2api.local
Admin password: $adminPassword

API base URL for local clients: http://127.0.0.1:18080/v1
PostgreSQL local port: 55432
Redis local port: 56379
"@ | Set-Content -LiteralPath $CredentialsFile -Encoding UTF8
  Write-Host "Created credentials: $CredentialsFile"
}

. $SecretsFile

if (-not (Get-Variable -Name Sub2ApiTotpEncryptionKey -ErrorAction SilentlyContinue)) {
  $Sub2ApiTotpEncryptionKey = New-HexSecret 32
  Add-Content -LiteralPath $SecretsFile -Encoding UTF8 -Value "`$Sub2ApiTotpEncryptionKey = `"$Sub2ApiTotpEncryptionKey`""
}

$env:PATH = "$($PgHome)\bin;$RedisHome;$env:PATH"

if (-not (Test-Path $SubExe)) {
  throw "Missing Sub2API binary: $SubExe"
}
if (-not (Test-Path (Join-Path $PgHome "bin\postgres.exe"))) {
  throw "Missing PostgreSQL runtime under $PgHome"
}
if (-not (Test-Path (Join-Path $RedisHome "redis-server.exe"))) {
  throw "Missing Redis runtime under $RedisHome"
}

$PgPwFile = Join-Path $Config "pgpass.txt"
if (-not (Test-Path (Join-Path $PgData "PG_VERSION"))) {
  $Sub2ApiPostgresPassword | Set-Content -LiteralPath $PgPwFile -Encoding ASCII -NoNewline
  & (Join-Path $PgHome "bin\initdb.exe") `
    -D $PgData `
    -U $Sub2ApiPostgresUser `
    --encoding=UTF8 `
    --locale=C `
    -A scram-sha-256 `
    --pwfile=$PgPwFile
}

function Wait-TcpPort([string]$HostName, [int]$Port, [int]$TimeoutSeconds = 30) {
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    try {
      $client = [Net.Sockets.TcpClient]::new()
      $iar = $client.BeginConnect($HostName, $Port, $null, $null)
      if ($iar.AsyncWaitHandle.WaitOne(500)) {
        $client.EndConnect($iar)
        $client.Close()
        return $true
      }
      $client.Close()
    } catch {
    }
    Start-Sleep -Milliseconds 500
  }
  return $false
}

$postgresListening = Get-NetTCPConnection -State Listen -LocalPort 55432 -ErrorAction SilentlyContinue
if (-not $postgresListening) {
  & (Join-Path $PgHome "bin\pg_ctl.exe") `
    -D $PgData `
    -l (Join-Path $Logs "postgres.log") `
    -o "-h 127.0.0.1 -p 55432" `
    start
}
if (-not (Wait-TcpPort "127.0.0.1" 55432 30)) {
  throw "PostgreSQL did not start on 127.0.0.1:55432. See $Logs\postgres.log"
}

$redisListening = Get-NetTCPConnection -State Listen -LocalPort 56379 -ErrorAction SilentlyContinue
if (-not $redisListening) {
  $redisArgs = @(
    "--bind", "127.0.0.1",
    "--port", "56379",
    "--dir", $RedisData,
    "--save", "60", "1",
    "--appendonly", "yes",
    "--requirepass", $Sub2ApiRedisPassword
  )
  $redisProcess = Start-Process `
    -FilePath (Join-Path $RedisHome "redis-server.exe") `
    -ArgumentList $redisArgs `
    -WorkingDirectory $RedisData `
    -WindowStyle Hidden `
    -PassThru
  $redisProcess.Id | Set-Content -LiteralPath (Join-Path $Run "redis.pid") -Encoding ASCII
}
if (-not (Wait-TcpPort "127.0.0.1" 56379 30)) {
  throw "Redis did not start on 127.0.0.1:56379"
}

$sub2apiListening = Get-NetTCPConnection -State Listen -LocalPort 18080 -ErrorAction SilentlyContinue
if ($sub2apiListening) {
  Write-Host "Sub2API already appears to be listening on http://127.0.0.1:18080"
  return
}

$env:DATA_DIR = $SubData
$env:AUTO_SETUP = "true"
$env:SERVER_HOST = "127.0.0.1"
$env:SERVER_PORT = "18080"
$env:SERVER_MODE = "release"
$env:RUN_MODE = "standard"
$env:TZ = "UTC"
$env:DATABASE_HOST = "127.0.0.1"
$env:DATABASE_PORT = "55432"
$env:DATABASE_USER = $Sub2ApiPostgresUser
$env:DATABASE_PASSWORD = $Sub2ApiPostgresPassword
$env:DATABASE_DBNAME = "sub2api"
$env:DATABASE_SSLMODE = "disable"
$env:REDIS_HOST = "127.0.0.1"
$env:REDIS_PORT = "56379"
$env:REDIS_PASSWORD = $Sub2ApiRedisPassword
$env:REDIS_DB = "0"
$env:ADMIN_EMAIL = $Sub2ApiAdminEmail
$env:ADMIN_PASSWORD = $Sub2ApiAdminPassword
$env:JWT_SECRET = $Sub2ApiJwtSecret
$env:TOTP_ENCRYPTION_KEY = $Sub2ApiTotpEncryptionKey
$env:HTTP_PROXY = "http://127.0.0.1:10809"
$env:HTTPS_PROXY = "http://127.0.0.1:10809"
$env:ALL_PROXY = "http://127.0.0.1:10809"
$env:http_proxy = $env:HTTP_PROXY
$env:https_proxy = $env:HTTPS_PROXY
$env:all_proxy = $env:ALL_PROXY
$env:NO_PROXY = "127.0.0.1,localhost,::1"
$env:no_proxy = $env:NO_PROXY
$env:LOG_OUTPUT_TO_FILE = "true"
$env:LOG_OUTPUT_FILE_PATH = (Join-Path $Logs "sub2api.log")
$env:SECURITY_URL_ALLOWLIST_ENABLED = "false"
$env:SECURITY_URL_ALLOWLIST_ALLOW_PRIVATE_HOSTS = "true"
$env:SECURITY_URL_ALLOWLIST_ALLOW_INSECURE_HTTP = "true"

if ($Foreground) {
  & $SubExe
} else {
  $subProcess = Start-Process `
    -FilePath $SubExe `
    -WorkingDirectory $Root `
    -RedirectStandardOutput (Join-Path $Logs "sub2api.out.log") `
    -RedirectStandardError (Join-Path $Logs "sub2api.err.log") `
    -WindowStyle Hidden `
    -PassThru
  $subProcess.Id | Set-Content -LiteralPath (Join-Path $Run "sub2api.pid") -Encoding ASCII
  if (-not (Wait-TcpPort "127.0.0.1" 18080 60)) {
    throw "Sub2API did not start on 127.0.0.1:18080. See $Logs\sub2api.err.log and $Logs\sub2api.log"
  }
  Write-Host "Sub2API started: http://127.0.0.1:18080"
  Write-Host "Credentials: $CredentialsFile"
}
