# Checks whether a Cloudflare Tunnel can run from this machine (e.g. before hosting Expenses on it).
# Starts a temporary Cloudflare "Quick Tunnel" to a dummy "Tunnel test OK" page: no Cloudflare account,
# no domain, no installation and no inbound firewall ports. Serves no data. Nothing is left running.
#
#   powershell -ExecutionPolicy Bypass -File test-tunnel.ps1
#
# Open the printed https://....trycloudflare.com address on a phone using MOBILE DATA (Wi-Fi off),
# then press Enter here. The address stops working as soon as the script ends.
# -SkipTunnel only checks the network and the local test page, without publishing anything.
param([int]$Port = 3100, [switch]$SkipTunnel)
$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 redraws Invoke-WebRequest's progress bar so often that a ~60 MB download
# can take many minutes; hiding it makes the download run at normal speed.
$ProgressPreference = 'SilentlyContinue'
$work = Join-Path $env:TEMP 'komfort-tunnel-test'
New-Item -ItemType Directory -Force $work | Out-Null

Write-Host "`n1. Outbound connections a tunnel needs" -ForegroundColor Cyan
$checks = @(
  @('region1.v2.argotunnel.com', 7844, 'tunnel connection (region 1)'),
  @('region2.v2.argotunnel.com', 7844, 'tunnel connection (region 2)'),
  @('api.trycloudflare.com', 443, 'Quick Tunnel service (test only)'),
  @('github.com', 443, 'download of cloudflared (only if not installed)'))
$blocked = 0
foreach ($c in $checks) {
  $ok = Test-NetConnection -ComputerName $c[0] -Port $c[1] -WarningAction SilentlyContinue -InformationLevel Quiet
  if ($ok) { Write-Host ("   OK       {0}:{1}  {2}" -f $c[0], $c[1], $c[2]) -ForegroundColor Green }
  else { Write-Host ("   BLOCKED  {0}:{1}  {2}" -f $c[0], $c[1], $c[2]) -ForegroundColor Red; $blocked++ }
}
if ($blocked) { Write-Host "   Some connections are blocked: ask IT to allow outbound TCP/UDP 7844 and TCP 443 to Cloudflare." -ForegroundColor Yellow }

Write-Host "`n2. Local test page on http://localhost:$Port/ (this machine only)" -ForegroundColor Cyan
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
$proc = $null
$hits = 0
function Send-TestPage($ctx) {
  $script:hits++
  $via = if ($ctx.Request.Headers['CF-Connecting-IP']) { 'through the Cloudflare tunnel' } else { 'locally' }
  Write-Host ("   {0}  request #{1} arrived {2}" -f (Get-Date -Format 'HH:mm:ss'), $script:hits, $via) -ForegroundColor Green
  $html = "<!DOCTYPE html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'><title>Tunnel test</title></head>" +
    "<body style='font-family:Segoe UI,Arial,sans-serif;text-align:center;padding:40px'><h1 style='color:#2e7d32'>&#10003; Tunnel test OK</h1>" +
    "<p>Served from $env:COMPUTERNAME through a Cloudflare Quick Tunnel.</p><p style='color:#777'>Request #$($script:hits) at $(Get-Date -Format 'HH:mm:ss')</p></body></html>"
  $bytes = [Text.Encoding]::UTF8.GetBytes($html)
  $ctx.Response.ContentType = 'text/html; charset=utf-8'
  $ctx.Response.Headers['Cache-Control'] = 'no-store'
  $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
  $ctx.Response.Close()
}
try {
  $pending = $listener.GetContextAsync()
  # Ask for the page and answer it at the same time, to prove the page works before publishing it.
  $client = (New-Object System.Net.WebClient).DownloadStringTaskAsync("http://localhost:$Port/")
  if (-not $pending.Wait(10000)) { throw "The local test page did not receive a request." }
  Send-TestPage $pending.Result; $pending = $listener.GetContextAsync()
  if (-not $client.Wait(10000) -or $client.Result -notmatch 'Tunnel test OK') { throw "The local test page did not respond correctly." }
  Write-Host "   Test page is up." -ForegroundColor Green
  if ($SkipTunnel) { Write-Host "`n-SkipTunnel given: nothing was published. Done." -ForegroundColor Cyan; return }

  Write-Host "`n3. cloudflared" -ForegroundColor Cyan
  $exe = (Get-Command cloudflared -ErrorAction SilentlyContinue).Source
  if (-not $exe) {
    foreach ($p in @("${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe", "$env:ProgramFiles\cloudflared\cloudflared.exe")) { if (Test-Path $p) { $exe = $p } }
  }
  if (-not $exe) {
    $exe = Join-Path $work 'cloudflared.exe'
    if (-not (Test-Path $exe)) {
      Write-Host "   Not installed; downloading the official release from GitHub into $work"
      [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
      # Download under a temporary name so an interrupted download is never mistaken for a complete one.
      Invoke-WebRequest -UseBasicParsing 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' -OutFile "$exe.part"
      Move-Item "$exe.part" $exe -Force
    }
  }
  Write-Host ("   " + (& $exe --version))

  Write-Host "`n4. Starting the Quick Tunnel" -ForegroundColor Cyan
  $log = Join-Path $work 'tunnel.log'
  Remove-Item $log -ErrorAction SilentlyContinue
  # The test page uses Windows' HTTP.sys, which rejects requests whose Host isn't "localhost"
  # ("Bad Request - Invalid Hostname"), so cloudflared rewrites the Host header. (The Node app doesn't need this.)
  $proc = Start-Process -FilePath $exe -ArgumentList @('tunnel', '--no-autoupdate', '--url', "http://localhost:$Port", '--http-host-header', 'localhost') `
    -RedirectStandardError $log -RedirectStandardOutput (Join-Path $work 'tunnel.out') -WindowStyle Hidden -PassThru
  $url = $null; $connected = $null
  for ($i = 0; $i -lt 60 -and -not ($url -and $connected); $i++) {
    Start-Sleep -Milliseconds 500
    if ($pending.IsCompleted) { Send-TestPage $pending.Result; $pending = $listener.GetContextAsync() }
    if (Test-Path $log) {
      $text = Get-Content $log -Raw
      if ($text -match 'https://[a-z0-9-]+\.trycloudflare\.com') { $url = $Matches[0] }
      if ($text -match 'Registered tunnel connection.*?location=(\S+).*?protocol=(\S+)') { $connected = "$($Matches[1]) using $($Matches[2])" }
    }
    if ($proc.HasExited) { break }
  }
  if (-not ($url -and $connected)) {
    Write-Host "   The tunnel did not connect. Last lines of $log :" -ForegroundColor Red
    if (Test-Path $log) { Get-Content $log -Tail 15 | ForEach-Object { Write-Host "   $_" } }
    return
  }
  Write-Host "   Connected to Cloudflare ($connected)." -ForegroundColor Green
  Write-Host "`n   Open this on a phone using MOBILE DATA (Wi-Fi off):" -ForegroundColor Yellow
  Write-Host "      $url`n" -ForegroundColor Yellow
  Write-Host "   Press Enter here to stop. Requests appear below as they arrive." -ForegroundColor Cyan
  Write-Host "   (Don't click inside this window: Windows pauses scripts while text is selected.)" -ForegroundColor DarkGray
  # Ignore keys pressed earlier (e.g. Enter during the download), so only a fresh Enter stops the tunnel.
  while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }
  while ($true) {
    if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Enter') { break }
    if ($pending.Wait(200)) { Send-TestPage $pending.Result; $pending = $listener.GetContextAsync() }
    if ($proc.HasExited) { Write-Host "   cloudflared stopped unexpectedly; see $log" -ForegroundColor Red; break }
  }
}
finally {
  if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force }
  $listener.Stop(); $listener.Close()
  Write-Host "`nStopped: the tunnel and test page are closed and the address no longer works." -ForegroundColor Cyan
  if ($hits) { Write-Host "Requests served: $hits" }
}
