# Expose the local OmniEdge Docker stack through a free Cloudflare Quick Tunnel.
#
#   powershell -ExecutionPolicy Bypass -File .\start-tunnel.ps1
#
# - Starts cloudflared for http://localhost:8080 (the container Nginx, loopback only).
# - Reads the generated https://<random>.trycloudflare.com hostname.
# - Adds that hostname to .env (ALLOWED_HOSTS / CSRF_TRUSTED_ORIGINS),
#   preserves the Tailscale Funnel address and other configured hosts, and enables HTTPS.
# - Applies the public settings to the api container.
# The URL is temporary: it changes every time the tunnel starts and stops working
# when this PC sleeps, shuts down or loses internet. Run .\stop-tunnel.ps1 to undo.
param([int]$Port = 8080)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$stateDir = Join-Path $root ".tunnel"
$logFile = Join-Path $stateDir "cloudflared.log"
$pidFile = Join-Path $stateDir "cloudflared.pid"
$urlFile = Join-Path $stateDir "url.txt"
$envFile = Join-Path $root ".env"
. (Join-Path $root "tunnel-settings.ps1")

function Find-Cloudflared {
    $cmd = Get-Command cloudflared -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @("${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe", "$env:ProgramFiles\cloudflared\cloudflared.exe")) {
        if (Test-Path $p) { return $p }
    }
    throw "cloudflared.exe not found. Install it from https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/"
}

function Wait-ApiHealthy {
    for ($i = 0; $i -lt 40; $i++) {
        $status = (docker inspect -f "{{.State.Health.Status}}" omniedge-api-1 2>$null)
        if ($status -eq "healthy") { return }
        Start-Sleep -Seconds 3
    }
    throw "The api container did not become healthy. Check: docker compose logs --tail=100 api"
}

Set-Location $root
New-Item -ItemType Directory -Force $stateDir | Out-Null

function Test-LocalHealth {
    try { return ((Invoke-RestMethod "http://localhost:$Port/api/v1/health/" -TimeoutSec 10).status -eq "ok") }
    catch { return $false }
}

Write-Host "Checking the local stack..."
docker compose up -d --no-recreate | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Docker Compose could not start the local stack." }
Wait-ApiHealthy
if (-not (Test-LocalHealth)) {
    # After a WSL/Docker Desktop restart the published port can stop forwarding
    # even though the containers are healthy; re-publishing it fixes that.
    Write-Host "localhost:$Port is not answering; recreating the nginx container (no data is stored there)..."
    docker compose up -d --force-recreate --no-deps nginx | Out-Null
    $ready = $false
    for ($i = 0; $i -lt 15 -and -not $ready; $i++) { Start-Sleep -Seconds 2; $ready = Test-LocalHealth }
    if (-not $ready) { throw "localhost:$Port still does not answer. Restart Docker Desktop, then run this script again." }
}
Write-Host "Local stack OK: http://localhost:$Port/api/v1/health/"

$previousUrl = Get-CloudflareTunnelUrl $urlFile
if ($previousUrl -and (Test-Path $pidFile)) {
    $existing = Get-Process -Id ([int](Get-Content $pidFile)) -ErrorAction SilentlyContinue
    if ($existing -and $existing.ProcessName -eq "cloudflared") {
        Set-TunnelSettings -EnvFile $envFile -Port $Port -AddUrl $previousUrl
        docker compose up -d --no-deps api | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Docker Compose could not apply the tunnel settings." }
        Wait-ApiHealthy
        Write-Host "The tunnel is already running: $previousUrl" -ForegroundColor Green
        Write-Host "Run .\stop-tunnel.ps1 first if you want a new URL."
        exit 0
    }
}

Write-Host "Starting Cloudflare Quick Tunnel for http://localhost:$Port ..."
if (Test-Path $logFile) { Remove-Item $logFile -Force }
$exe = Find-Cloudflared
$process = Start-Process -FilePath $exe -ArgumentList @("tunnel", "--no-autoupdate", "--url", "http://localhost:$Port") `
    -RedirectStandardError $logFile -RedirectStandardOutput (Join-Path $stateDir "cloudflared.out") `
    -WindowStyle Hidden -PassThru

try {
    $hostName = $null
    for ($i = 0; $i -lt 60 -and -not $hostName; $i++) {
        Start-Sleep -Seconds 1
        if ($process.HasExited) { throw "cloudflared exited. See $logFile" }
        if (Test-Path $logFile) {
            $match = Select-String -Path $logFile -Pattern "https://([a-z0-9-]+\.trycloudflare\.com)" | Select-Object -First 1
            if ($match) { $hostName = $match.Matches[0].Groups[1].Value }
        }
    }
    if (-not $hostName) { throw "No tunnel URL after 60 seconds. See $logFile" }
    $url = "https://$hostName"

    Write-Host "Configuring Django for $hostName ..."
    Set-TunnelSettings -EnvFile $envFile -Port $Port -AddUrl $url -RemoveUrl $previousUrl
    Set-Content -Path $urlFile -Value $url -Encoding ascii
    Set-Content -Path $pidFile -Value $process.Id -Encoding ascii
} catch {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
    throw
}

docker compose up -d --no-deps api | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Docker Compose could not apply the tunnel settings." }
Wait-ApiHealthy

Write-Host "Waiting for the public URL to respond..."
$ok = $false
for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
    try {
        $remote = Invoke-RestMethod "$url/api/v1/health/" -TimeoutSec 15
        $ok = ($remote.status -eq "ok")
    } catch { Start-Sleep -Seconds 3 }
}

Write-Host ""
if ($ok) { Write-Host "OmniEdge is public at: $url" -ForegroundColor Green }
else { Write-Host "Tunnel started at $url but the health check has not answered yet; retry in a minute." -ForegroundColor Yellow }
Write-Host "Health: $url/api/v1/health/"
Write-Host "While the tunnel runs, use the public URL (http://localhost:$Port redirects to HTTPS)."
Write-Host "Keep this PC awake and online. Stop with: .\stop-tunnel.ps1"
