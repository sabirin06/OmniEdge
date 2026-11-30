# Stop the Cloudflare Quick Tunnel while keeping other configured addresses.
#
#   powershell -ExecutionPolicy Bypass -File .\stop-tunnel.ps1
#
# Stops the cloudflared process started by start-tunnel.ps1 and removes its
# hostname and origin from .env. HTTPS stays enabled for Tailscale Funnel.
param([int]$Port = 8080)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$stateDir = Join-Path $root ".tunnel"
$pidFile = Join-Path $stateDir "cloudflared.pid"
$urlFile = Join-Path $stateDir "url.txt"
$envFile = Join-Path $root ".env"
. (Join-Path $root "tunnel-settings.ps1")

Set-Location $root
$url = Get-CloudflareTunnelUrl $urlFile

if (Test-Path $pidFile) {
    $tunnelPid = [int](Get-Content $pidFile)
    $process = Get-Process -Id $tunnelPid -ErrorAction SilentlyContinue
    if ($process -and $process.ProcessName -eq "cloudflared") {
        Stop-Process -Id $tunnelPid -Force
        Write-Host "Stopped cloudflared (PID $tunnelPid)."
    } else {
        Write-Host "No running tunnel process found for PID $tunnelPid."
    }
    Remove-Item $pidFile -Force
} else {
    Write-Host "No tunnel PID file found; nothing to stop."
}
if ($url -and (Test-Path $envFile)) {
    Set-TunnelSettings -EnvFile $envFile -Port $Port -RemoveUrl $url
    docker compose up -d --no-deps api | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Docker Compose could not apply the tunnel settings." }
    Write-Host "Removed the Cloudflare address from OmniEdge: $url"
}
if (Test-Path $urlFile) { Remove-Item $urlFile -Force }
