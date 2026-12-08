# Shared helpers for the deploy\*.ps1 scripts (Windows PowerShell 5.1 compatible). Dot-source it.
$ProgressPreference = 'SilentlyContinue'   # PowerShell 5.1's progress bars make web requests very slow

function Write-Step([string]$text) { Write-Host "`n$text" -ForegroundColor Cyan }
function Write-Ok([string]$text) { Write-Host "  OK  $text" -ForegroundColor Green }
function Write-Warn([string]$text) { Write-Host "  !   $text" -ForegroundColor Yellow }
function Stop-WithError([string]$text) { Write-Host "  X   $text" -ForegroundColor Red; exit 1 }

function Test-IsAdmin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Runs a program and stops the script if it fails.
function Invoke-Native {
  $exe = $args[0]; $rest = @($args | Select-Object -Skip 1)
  & $exe @rest
  if ($LASTEXITCODE -ne 0) { Stop-WithError "$exe $($rest -join ' ') failed (exit code $LASTEXITCODE)." }
}

# Reads a .env file with Node's own parser (deploy\read-env.js), so checks see exactly what the app sees.
function Read-EnvFile([string]$path) {
  $json = (& node (Join-Path $PSScriptRoot 'read-env.js') $path) -join "`n"
  if ($LASTEXITCODE -ne 0) { Stop-WithError "Could not read $path." }
  $cfg = @{}
  ($json | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = [string]$_.Value }
  return $cfg
}

# Stops the app: the scheduled task, its run-server.ps1 wrapper and the Node process it started.
# Returns $true if anything was running.
function Stop-ExpensesApp([string]$TaskName = 'KomfortExpenses') {
  $wrappers = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*run-server.ps1*' })
  $nodes = @(foreach ($w in $wrappers) { Get-CimInstance Win32_Process -Filter "Name='node.exe' AND ParentProcessId=$($w.ProcessId)" })
  $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  $taskRunning = $task -and $task.State -eq 'Running'
  if ($taskRunning) { Stop-ScheduledTask -TaskName $TaskName }
  # Wrappers first, so they can't restart Node after it is stopped.
  foreach ($p in $wrappers + $nodes) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
  return [bool]($taskRunning -or $wrappers.Count)
}

# Waits until the app answers on this machine. Returns $true once it does.
function Wait-ForApp([int]$Port = 3000, [int]$Seconds = 60) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    try {
      $r = Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$Port/" -TimeoutSec 5
      if ($r.StatusCode -eq 200) { return $true }
    } catch { }
    Start-Sleep -Seconds 2
  }
  return $false
}
