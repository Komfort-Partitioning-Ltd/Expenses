# Gathers what's needed to troubleshoot Komfort Expenses on this server, in one go.
# Safe to share: it prints setting NAMES and LENGTHS only (never secret values), and email addresses
# in the log lines are blanked out. Also saved to expenses-diagnose.txt on the desktop.
#   powershell -ExecutionPolicy Bypass -File deploy\diagnose.ps1
param([string]$AppDir = (Resolve-Path "$PSScriptRoot\..").Path, [string]$TaskName = 'KomfortExpenses')
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$out = New-Object System.Collections.Generic.List[string]
function Add-Line([string]$text = '') { $out.Add($text) }
function Add-Section([string]$title) { Add-Line ''; Add-Line "== $title ==" }
$redact = { param($s) ($s -replace '[\w.+-]+@[\w-]+(\.[\w-]+)+', '<email>') }
Set-Location $AppDir

Add-Line "Komfort Expenses diagnostics - $env:COMPUTERNAME - $(Get-Date -Format s)"
Add-Line "App folder: $AppDir   Git commit: $((git rev-parse --short HEAD 2>$null)) on $((git rev-parse --abbrev-ref HEAD 2>$null))"
$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
Add-Line "Node: $(if ($nodeCmd) { (& node --version) + ' at ' + $nodeCmd.Source } else { 'NOT FOUND on PATH' })"

Add-Section 'Settings file (.env)'
$envFile = Join-Path $AppDir '.env'
$cfg = @{}
if (-not (Test-Path $envFile)) { Add-Line '.env NOT FOUND' }
else {
  $bytes = [IO.File]::ReadAllBytes($envFile)
  $encoding = if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { 'UTF-16 (Node CANNOT read this: re-save as UTF-8)' }
    elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 'UTF-8 with BOM (fine)' } else { 'UTF-8/ANSI (fine)' }
  Add-Line "Encoding: $encoding"
  Get-ChildItem -Force (Join-Path $AppDir '.env*') | ForEach-Object { Add-Line "File present: $($_.Name) ($($_.Length) bytes)" }
  Add-Line 'As Node reads it (lengths only):'
  try {
    $json = (& node (Join-Path $PSScriptRoot 'read-env.js') $envFile) -join "`n"
    ($json | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = [string]$_.Value }
  } catch { Add-Line "  Could not parse: $($_.Exception.Message)" }
  foreach ($k in 'PORT','HOST','DATA_DIR','JWT_SECRET','APP_URL','MICROSOFT_TENANT_ID','MICROSOFT_CLIENT_ID','MICROSOFT_CLIENT_SECRET','MICROSOFT_REDIRECT_URI','GRAPH_CLIENT_ID','ADMIN_LOGIN_ENABLED') {
    $v = $cfg[$k]
    $shown = if (-not $v) { 'MISSING/empty' } elseif ($k -in 'PORT','HOST','DATA_DIR','APP_URL','MICROSOFT_REDIRECT_URI','ADMIN_LOGIN_ENABLED') { $v } else { "$($v.Length) characters" }
    Add-Line ("  {0,-24} {1}" -f $k, $shown)
  }
  Add-Line 'Names as written in the file (values hidden):'
  Get-Content $envFile | Where-Object { $_ -match '=' -and $_ -notmatch '^\s*#' } | ForEach-Object {
    $name, $value = $_ -split '=', 2
    $flags = @()
    if ($name -ne $name.Trim()) { $flags += 'spaces around name' }
    if ($value -match '^\s*["'']' -and $value.Trim()[-1] -notin '"', "'") { $flags += 'opening quote not closed' }
    if ($value -match '^[^"''].*#') { $flags += "contains '#' (Node cuts the value there)" }
    Add-Line ("  [{0}] value {1} chars{2}" -f $name, $value.Trim().Length, $(if ($flags) { ' <- ' + ($flags -join ', ') } else { '' }))
  }
  Add-Line 'Permissions:'
  (icacls $envFile) | Where-Object { $_.Trim() } | ForEach-Object { Add-Line "  $_" }
}

Add-Section 'Set system-wide (would override .env)'
foreach ($k in 'JWT_SECRET','DATA_DIR','MICROSOFT_TENANT_ID','MICROSOFT_CLIENT_ID','MICROSOFT_CLIENT_SECRET','MICROSOFT_REDIRECT_URI','PORT','HOST') {
  $m = [Environment]::GetEnvironmentVariable($k, 'Machine'); $u = [Environment]::GetEnvironmentVariable($k, 'User')
  if ($m -or $u) { Add-Line "  $k is set: machine=$([bool]$m) user=$([bool]$u)" }
}
if ($out[-1] -like '== Set system-wide*') { Add-Line '  none' }

Add-Section 'Scheduled task'
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $task) { Add-Line "  '$TaskName' NOT registered" } else {
  Add-Line "  State: $($task.State)   Runs as: $($task.Principal.UserId)"
  Add-Line "  Starts: $($task.Actions[0].Execute) $($task.Actions[0].Arguments)"
  Add-Line "  In folder: $($task.Actions[0].WorkingDirectory)"
}

Add-Section 'What is answering on the app port'
$port = if ($cfg.PORT) { [int]$cfg.PORT } else { 3000 }
$listen = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
if (-not $listen) { Add-Line "  Nothing is listening on port $port" }
foreach ($l in $listen) {
  $p = Get-CimInstance Win32_Process -Filter "ProcessId=$($l.OwningProcess)"
  $user = try { (Get-Process -Id $l.OwningProcess -IncludeUserName -ErrorAction Stop).UserName } catch { 'unknown (run as administrator)' }
  $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($p.ParentProcessId)" -ErrorAction SilentlyContinue
  Add-Line "  $($l.LocalAddress):$port  process $($p.ProcessId) $($p.Name) as $user"
  Add-Line "  Command: $($p.CommandLine)"
  Add-Line "  Started by: $(if ($parent) { $parent.CommandLine } else { 'process no longer running' })"
}
foreach ($path in '/api/auth/microsoft/config') {
  try { Add-Line "  GET $path -> $((Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$port$path" -TimeoutSec 10).Content)" }
  catch { Add-Line "  GET $path -> failed: $($_.Exception.Message)" }
}

Add-Section 'Last lines of logs\server.log'
$log = Join-Path $AppDir 'logs\server.log'
if (Test-Path $log) { Get-Content $log -Tail 25 | ForEach-Object { Add-Line ('  ' + (& $redact $_)) } } else { Add-Line '  no log file yet' }

$report = Join-Path ([Environment]::GetFolderPath('Desktop')) 'expenses-diagnose.txt'
$out | Set-Content -Path $report -Encoding UTF8
$out | ForEach-Object { Write-Host $_ }
Write-Host "`nSaved to $report (no secret values in it)." -ForegroundColor Cyan
