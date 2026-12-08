# Updates Komfort Expenses on this server to the latest code on GitHub, safely:
#  1. Shows what's new and asks before changing anything.
#  2. Stops the Cloudflare Tunnel first (visitors see a Cloudflare error page for a minute or two), then
#     waits for the app to save its last changes, then stops the app.
#  3. Pulls the code, installs dependencies and runs the tests. If anything fails, it goes back to the
#     previous version automatically.
#  4. Starts the app, checks it answers, and starts the tunnel again.
# From an ELEVATED PowerShell in the app folder:
#   powershell -ExecutionPolicy Bypass -File deploy\update-app.ps1
param(
  [string]$AppDir = (Resolve-Path "$PSScriptRoot\..").Path,
  [string]$TaskName = 'KomfortExpenses',
  [string]$TunnelService = 'cloudflared',
  [switch]$Yes   # don't ask for confirmation
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
if (-not (Test-IsAdmin)) { Stop-WithError 'Run this from an elevated PowerShell (Run as administrator).' }
Set-Location $AppDir
$cfg = Read-EnvFile (Join-Path $AppDir '.env')
$port = if ($cfg.PORT) { [int]$cfg.PORT } else { 3000 }

Write-Step 'Checking for updates'
if (git status --porcelain --untracked-files=no) { Stop-WithError 'Files in the app folder have been edited locally. Undo or commit those changes first (git status shows them).' }
$branch = (git rev-parse --abbrev-ref HEAD).Trim()
Invoke-Native git fetch --quiet origin $branch
$before = (git rev-parse HEAD).Trim()
$incoming = @(git log --oneline "HEAD..origin/$branch")
if (-not $incoming.Count) { Write-Ok "Already up to date ($branch at $($before.Substring(0, 7)))."; exit 0 }
Write-Host "  $($incoming.Count) new change(s) on ${branch}:"
$incoming | ForEach-Object { Write-Host "    $_" }
if (-not $Yes -and (Read-Host "`n  Take the site offline for a minute or two and update? (y/n)") -ne 'y') { Write-Host '  Cancelled; nothing changed.'; exit 0 }

$tunnel = Get-Service -Name $TunnelService -ErrorAction SilentlyContinue
Write-Step 'Stopping'
if ($tunnel -and $tunnel.Status -eq 'Running') { Stop-Service $tunnel.Name; Write-Ok 'Tunnel stopped: no new visitors reach the app' }
elseif (-not $tunnel) { Write-Warn "No '$TunnelService' service found; stopping the app without stopping the tunnel." }
# The app writes changes to disk every 4 seconds; with no new requests arriving, wait for the last save.
Start-Sleep -Seconds 10
$null = Stop-ExpensesApp -TaskName $TaskName
Write-Ok 'App stopped'

function Restore-Previous([string]$why) {
  Write-Warn "$why Going back to the previous version ($($before.Substring(0, 7)))."
  git reset --hard --quiet $before
  npm ci --no-audit --no-fund --loglevel=error
  $script:failed = $true
}
$failed = $false
Write-Step 'Updating'
git merge --ff-only --quiet "origin/$branch"
if ($LASTEXITCODE -ne 0) { Restore-Previous 'Could not apply the update.' }
if (-not $failed) {
  npm ci --no-audit --no-fund --loglevel=error
  if ($LASTEXITCODE -ne 0) { Restore-Previous 'Installing dependencies failed.' }
}
if (-not $failed) {
  Write-Host '  Running the tests...'
  # PowerShell 5.1 treats captured stderr lines as errors; don't let that stop the script here.
  $ErrorActionPreference = 'Continue'
  $testOutput = npm test 2>&1 | ForEach-Object { "$_" }
  $testExit = $LASTEXITCODE
  $ErrorActionPreference = 'Stop'
  if ($testExit -ne 0) {
    $testOutput | Select-String -Pattern '^not ok|^# (pass|fail)|failing|Error' | Select-Object -First 15 | ForEach-Object { Write-Host "    $_" }
    Restore-Previous 'The tests failed.'
  }
}
if (-not $failed) { Write-Ok "Updated to $((git rev-parse --short HEAD).Trim()); tests passed" }

Write-Step 'Starting'
Start-ScheduledTask -TaskName $TaskName
if (-not (Wait-ForApp -Port $port)) {
  Write-Warn "The app is not answering on port $port. The tunnel has been left stopped. Check logs\server.log."
  exit 1
}
Write-Ok 'App is answering'
if ($tunnel) { Start-Service $tunnel.Name; Write-Ok 'Tunnel started: the site is back online' }
if ($failed) { Write-Warn 'The update was NOT applied; the site is running the previous version.'; exit 1 }
