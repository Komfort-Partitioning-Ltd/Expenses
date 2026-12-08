# Keeps the Expenses server running: if Node exits for any reason, it is restarted after 5 seconds.
# Started at boot by the scheduled task from install-app-task.ps1. Output goes to logs\server.log,
# which is rotated at 10 MB (server.log.1 ... server.log.5 are kept).
param(
  [string]$AppDir = (Resolve-Path "$PSScriptRoot\..").Path,
  [string]$NodePath = 'node',
  [double]$MaxLogMB = 10
)
Set-Location $AppDir
$logDir = Join-Path $AppDir 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$log = Join-Path $logDir 'server.log'
$maxBytes = [long]($MaxLogMB * 1MB)
$keep = 5

function Write-Log([string]$line) {
  try {
    if ((Test-Path $log) -and (Get-Item $log).Length -ge $maxBytes) {
      for ($i = $keep - 1; $i -ge 1; $i--) {
        if (Test-Path "$log.$i") { Move-Item "$log.$i" "$log.$($i + 1)" -Force }
      }
      Move-Item $log "$log.1" -Force
    }
    Add-Content -Path $log -Value $line
  } catch { }  # never let logging problems stop the server
}

while ($true) {
  Write-Log "[$(Get-Date -Format s)] starting server"
  # Stream Node's output line by line so the log can be rotated while it runs.
  & $NodePath --env-file-if-exists=.env server.js 2>&1 | ForEach-Object { Write-Log "$_" }
  Write-Log "[$(Get-Date -Format s)] server exited with code $LASTEXITCODE; restarting in 5s"
  Start-Sleep -Seconds 5
}
