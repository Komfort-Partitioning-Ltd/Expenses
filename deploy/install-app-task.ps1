# Installs Komfort Expenses on this Windows server, ready to be published through a Cloudflare Tunnel.
#  1. Checks the set-up: Node version, dependencies, .env settings, and that the database is in place.
#  2. Locks down the settings file and the data folder (administrators and the app only).
#  3. Registers a scheduled task that starts the app at boot under the built-in low-privilege
#     LOCAL SERVICE account (not SYSTEM), and confirms it is answering on 127.0.0.1.
# deploy\run-server.ps1 restarts Node if it ever exits. Safe to run again (e.g. after changing .env).
#
# From an ELEVATED PowerShell ("Run as administrator") in the app folder:
#   powershell -ExecutionPolicy Bypass -File deploy\install-app-task.ps1
param(
  [string]$AppDir = (Resolve-Path "$PSScriptRoot\..").Path,
  [string]$TaskName = 'KomfortExpenses',
  # Only for a brand-new installation with no existing data: allows starting without a database
  # file (the app then creates an empty one with a temporary 'admin' account).
  [switch]$AllowEmptyDatabase,
  # Only run the checks: no admin rights needed and nothing is changed.
  [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $CheckOnly -and -not (Test-IsAdmin)) { Stop-WithError 'Run this from an elevated PowerShell (Run as administrator).' }

Write-Step 'Checking the set-up'
$node = (Get-Command node -ErrorAction SilentlyContinue).Source
if (-not $node) { Stop-WithError 'Node.js is not installed or not on PATH. Install Node 22 LTS (nodejs.org), then open a new PowerShell.' }
$nodeVersion = (& $node -p 'process.versions.node').Trim()
if ([version]$nodeVersion -lt [version]'22.13.0') { Stop-WithError "Node $nodeVersion is too old; 22.13 or newer is needed." }
Write-Ok "Node $nodeVersion ($node)"
if (-not (Test-Path (Join-Path $AppDir 'node_modules\express'))) { Stop-WithError "Dependencies are missing: run 'npm ci' in $AppDir first." }
Write-Ok 'Dependencies installed'

$envFile = Join-Path $AppDir '.env'
if (-not (Test-Path $envFile)) { Stop-WithError "Create $envFile first: copy .env.example to .env and fill it in." }
$cfg = Read-EnvFile $envFile
foreach ($line in Get-Content $envFile) {
  # Node treats an unquoted # as the start of a comment, silently cutting the value short.
  if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([^"''\s].*)$' -and $Matches[2].Contains('#')) {
    Write-Warn "The value of $($Matches[1]) contains '#': Node ignores everything from it onwards. Put the value in double quotes, e.g. $($Matches[1])=""..."""
  }
}
$missing = @('JWT_SECRET', 'DATA_DIR', 'APP_URL', 'MICROSOFT_TENANT_ID', 'MICROSOFT_CLIENT_ID', 'MICROSOFT_CLIENT_SECRET', 'MICROSOFT_REDIRECT_URI') |
  Where-Object { -not $cfg[$_] }
if ($missing) { Stop-WithError ".env is missing: $($missing -join ', ')" }
if ($cfg.JWT_SECRET.Length -lt 32) { Stop-WithError 'JWT_SECRET must be at least 32 characters (see .env.example for how to generate one).' }
$uuid = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
if ($cfg.MICROSOFT_TENANT_ID -notmatch $uuid -or $cfg.MICROSOFT_CLIENT_ID -notmatch $uuid) { Stop-WithError 'MICROSOFT_TENANT_ID and MICROSOFT_CLIENT_ID must be the GUIDs from the Entra app registration.' }
$appUrl = $cfg.APP_URL.TrimEnd('/')
if ($appUrl -notmatch '^https://') { Stop-WithError "APP_URL must be the public https:// address (e.g. https://komfortexpenses.co.uk)." }
if ($cfg.MICROSOFT_REDIRECT_URI -ne "$appUrl/api/auth/microsoft/callback") {
  Stop-WithError "MICROSOFT_REDIRECT_URI should be $appUrl/api/auth/microsoft/callback (and registered in Entra)."
}
if ($cfg.HOST -and $cfg.HOST -notin @('127.0.0.1', 'localhost', '::1')) {
  Stop-WithError "HOST=$($cfg.HOST) would make the app reachable on the network, bypassing the tunnel. Use HOST=127.0.0.1."
}
if ($cfg.RENDER) { Stop-WithError 'Remove RENDER from .env: it is only for the Render service.' }
if ($cfg.ADMIN_LOGIN_ENABLED -eq 'true') { Write-Warn 'ADMIN_LOGIN_ENABLED=true: set it to false unless you need the break-glass /admin sign-in right now.' }
if ($cfg.ADMIN_SETUP_KEY) { Write-Warn 'Remove ADMIN_SETUP_KEY from .env: it is not needed on this server.' }
if (-not ($cfg.GRAPH_CLIENT_ID -or $cfg.SMTP_HOST)) { Write-Warn 'No email settings (GRAPH_* or SMTP_*): notification emails will not be sent.' }
$port = if ($cfg.PORT) { [int]$cfg.PORT } else { 3000 }
Write-Ok ".env settings look complete (public address $appUrl, local port $port)"

$dataDir = $cfg.DATA_DIR
if (-not [IO.Path]::IsPathRooted($dataDir)) { Stop-WithError "DATA_DIR must be a full path such as D:\KomfortExpenses\data." }
$dataDir = [IO.Path]::GetFullPath($dataDir).TrimEnd('\')
if ($dataDir.StartsWith($AppDir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
  Write-Warn 'DATA_DIR is inside the app folder. A folder elsewhere (e.g. D:\KomfortExpenses\data) keeps data and code apart.'
}
if (-not $CheckOnly) { New-Item -ItemType Directory -Force $dataDir | Out-Null }
$db = Join-Path $dataDir 'expenses-system.db'
if (Test-Path $db) {
  # Prove the file is a complete database; prints only record counts.
  $counts = & $node (Join-Path $AppDir 'deploy\check-database.js') $db
  if ($LASTEXITCODE -ne 0) { Stop-WithError "$db could not be opened as a database: $counts" }
  Write-Ok ("Database found ({0:N0} MB): {1}" -f ((Get-Item $db).Length / 1MB), $counts)
} else {
  $others = Get-ChildItem $dataDir -Filter '*.db' -File -ErrorAction SilentlyContinue
  if ($others) { Write-Warn "Found $($others[0].Name) in $dataDir. The app only uses a file named expenses-system.db: rename your copy to that." }
  if (-not $AllowEmptyDatabase) {
    Stop-WithError "No database at $db. Put the copy downloaded from the live site there (named expenses-system.db). For a brand-new empty system only, re-run with -AllowEmptyDatabase."
  }
  Write-Warn 'Starting with an EMPTY database (-AllowEmptyDatabase).'
}

if ($CheckOnly) { Write-Host "`nChecks passed. Nothing was changed (-CheckOnly)." -ForegroundColor Cyan; exit 0 }

Write-Step 'Locking down files (administrators + the app only)'
# Well-known SIDs, so this works whatever the Windows display language.
$admins = '*S-1-5-32-544'; $system = '*S-1-5-18'; $localService = '*S-1-5-19'
Invoke-Native icacls $dataDir /inheritance:r /grant:r "${admins}:(OI)(CI)F" "${system}:(OI)(CI)F" "${localService}:(OI)(CI)M" /Q
if (Get-ChildItem $dataDir -Force) { Invoke-Native icacls "$dataDir\*" /reset /T /C /Q }  # contents inherit from the folder
Write-Ok "$dataDir : database and backups readable only by administrators and the app"
Invoke-Native icacls $envFile /inheritance:r /grant:r "${admins}:F" "${system}:F" "${localService}:R" /Q
Write-Ok '.env (secrets): administrators full, the app read-only'
$logDir = Join-Path $AppDir 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
Invoke-Native icacls $AppDir /grant "${localService}:(OI)(CI)RX" /Q
Invoke-Native icacls $logDir /grant "${localService}:(OI)(CI)M" /Q
Write-Ok 'App folder: the app can read it and write only its logs'

Write-Step "Registering the '$TaskName' task"
$wasRunning = Stop-ExpensesApp -TaskName $TaskName
if ($wasRunning) { Write-Ok 'Stopped the running copy' }
$busy = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
if ($busy) { Stop-WithError "Port $port is already in use by process $($busy[0].OwningProcess). Stop it or set PORT in .env." }
$account = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-19').Translate([Security.Principal.NTAccount]).Value
$script = Join-Path $AppDir 'deploy\run-server.ps1'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory $AppDir `
  -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -AppDir `"$AppDir`" -NodePath `"$node`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable `
  -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
$principal = New-ScheduledTaskPrincipal -UserId $account -LogonType ServiceAccount -RunLevel Limited
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName
Write-Ok "Registered to start at boot as $account"

Write-Step 'Waiting for the app to answer on this machine'
if (Wait-ForApp -Port $port) {
  Write-Ok "Komfort Expenses is running at http://127.0.0.1:$port (local only)."
  $signIn = $null
  try { $signIn = Invoke-RestMethod "http://127.0.0.1:$port/api/auth/microsoft/config" -TimeoutSec 10 } catch { }
  if (-not ($signIn -and $signIn.enabled)) {
    Write-Warn 'But Microsoft sign-in is NOT switched on in the running app, so nobody could sign in.'
    Write-Warn 'Run: powershell -ExecutionPolicy Bypass -File deploy\diagnose.ps1'
    exit 1
  }
  Write-Ok 'Microsoft sign-in is switched on'
  Write-Host "`nNext: point the Cloudflare Tunnel at http://127.0.0.1:$port (see HOSTING.md)." -ForegroundColor Cyan
} else {
  Write-Warn "The app did not answer within 60 seconds. Last lines of $logDir\server.log:"
  if (Test-Path "$logDir\server.log") { Get-Content "$logDir\server.log" -Tail 20 | ForEach-Object { Write-Host "    $_" } }
  exit 1
}
