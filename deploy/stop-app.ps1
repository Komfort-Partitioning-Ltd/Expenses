# Stops Komfort Expenses on this server (e.g. before replacing the database file), after giving it
# time to save its latest changes. Start it again with:  Start-ScheduledTask KomfortExpenses
# (or re-run deploy\install-app-task.ps1, which also re-checks the set-up).
# From an ELEVATED PowerShell:  powershell -ExecutionPolicy Bypass -File deploy\stop-app.ps1
param([string]$TaskName = 'KomfortExpenses', [string]$TunnelService = 'cloudflared', [switch]$KeepTunnel)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
if (-not (Test-IsAdmin)) { Stop-WithError 'Run this from an elevated PowerShell (Run as administrator).' }
$tunnel = Get-Service -Name $TunnelService -ErrorAction SilentlyContinue
if (-not $KeepTunnel -and $tunnel -and $tunnel.Status -eq 'Running') {
  Stop-Service $tunnel.Name
  Write-Ok "Tunnel stopped (start it again with: Start-Service $($tunnel.Name))"
}
Write-Host '  Waiting 10 seconds for the app to save its latest changes...'
Start-Sleep -Seconds 10
if (Stop-ExpensesApp -TaskName $TaskName) { Write-Ok 'App stopped' } else { Write-Ok 'App was not running' }
