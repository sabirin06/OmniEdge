function Get-CloudflareTunnelUrl([string]$UrlFile) {
    if (Test-Path -LiteralPath $UrlFile) {
        $url = ([string](Get-Content -LiteralPath $UrlFile -Raw)).Trim()
        if ($url -match '^https://[a-z0-9-]+\.trycloudflare\.com$') { return $url }
    }
}

function Set-TunnelSettings {
    param(
        [Parameter(Mandatory)][string]$EnvFile,
        [int]$Port = 8080,
        [uri]$AddUrl,
        [uri]$RemoveUrl
    )

    if (-not (Test-Path -LiteralPath $EnvFile)) {
        throw ".env not found. Copy .env.example to .env first."
    }

    $lines = [System.Collections.Generic.List[string]]([IO.File]::ReadAllLines($EnvFile))
    $entries = [ordered]@{
        ALLOWED_HOSTS = @("localhost", "127.0.0.1")
        CSRF_TRUSTED_ORIGINS = @("http://localhost:$Port")
        HTTPS_ENABLED = @()
    }
    $lineIndexes = @{}
    $comments = @{}
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*(?<key>ALLOWED_HOSTS|CSRF_TRUSTED_ORIGINS|HTTPS_ENABLED)\s*=\s*(?<value>.*?)(?<comment>\s+#.*)?$') {
            $key = $Matches.key
            $lineIndexes[$key] = $i
            $comments[$key] = $Matches.comment
            $values = $Matches.value.Trim().Trim([char[]]@('"', "'"))
            $entries[$key] = @($values.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    }

    if ($RemoveUrl) {
        $removeOrigin = $RemoveUrl.GetLeftPart([UriPartial]::Authority)
        $entries.ALLOWED_HOSTS = @($entries.ALLOWED_HOSTS | Where-Object { $_ -ne $RemoveUrl.Host })
        $entries.CSRF_TRUSTED_ORIGINS = @($entries.CSRF_TRUSTED_ORIGINS | Where-Object { $_ -ne $removeOrigin })
    }
    if ($AddUrl) {
        $entries.ALLOWED_HOSTS += $AddUrl.Host
        $entries.CSRF_TRUSTED_ORIGINS += $AddUrl.GetLeftPart([UriPartial]::Authority)
    }
    # Keep secure cookies and HTTPS redirects while a public HTTPS origin is configured.
    $entries.HTTPS_ENABLED = [string][bool]($entries.CSRF_TRUSTED_ORIGINS -match '^https://')

    $changed = $false
    foreach ($key in $entries.Keys) {
        $value = ($entries[$key] | Select-Object -Unique) -join ','
        $line = "$key=$value$($comments[$key])"
        if (-not $lineIndexes.ContainsKey($key)) {
            $lines.Add($line)
            $changed = $true
        } elseif ($lines[$lineIndexes[$key]] -cne $line) {
            $lines[$lineIndexes[$key]] = $line
            $changed = $true
        }
    }
    if ($changed) {
        [IO.File]::WriteAllLines($EnvFile, $lines, (New-Object System.Text.UTF8Encoding($false)))
    }
}
