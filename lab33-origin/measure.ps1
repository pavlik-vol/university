#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateRange(1, 20)][int]$Samples = 10,
    [ValidateRange(0, 3)][int]$Warmup = 2
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

function Get-Lab33Headers {
    param([string]$Path)
    $result = @{}
    foreach ($line in (Get-Content -LiteralPath $Path)) {
        if ($line -match '^HTTP/') { $result = @{} }
        elseif ($line -match '^([^:]+):\s*(.*)$') {
            $result[$Matches[1].ToLowerInvariant()] = $Matches[2].Trim()
        }
    }
    return $result
}

function Get-Lab33Header {
    param([hashtable]$Headers, [string]$Name)
    if ($Headers.ContainsKey($Name)) { return [string]$Headers[$Name] }
    return ''
}

function Get-Lab33Stats {
    param([double[]]$Values)
    if ($Values.Count -eq 0) { return $null }
    $sorted = @($Values | Sort-Object)
    $p95index = ($sorted.Count - 1) * 0.95
    $lo = [int][Math]::Floor($p95index)
    $hi = [int][Math]::Ceiling($p95index)
    $p95 = $sorted[$lo] + ($sorted[$hi] - $sorted[$lo]) * ($p95index - $lo)
    $medianIndex = ($sorted.Count - 1) / 2.0
    $median = ($sorted[[int][Math]::Floor($medianIndex)] + $sorted[[int][Math]::Ceiling($medianIndex)]) / 2
    return [PSCustomObject]@{
        count = $sorted.Count
        avg = [Math]::Round(($Values | Measure-Object -Average).Average, 3)
        median = [Math]::Round($median, 3)
        p95 = [Math]::Round($p95, 3)
        min = [Math]::Round($sorted[0], 3)
        max = [Math]::Round($sorted[-1], 3)
    }
}

function Invoke-Lab33Request {
    param([string]$Route, [string]$Phase, [int]$Round)
    if ($Route -eq 'direct') { $url = 'https://origin.pavlick.dpdns.org:8443/api/time' }
    else { $url = 'https://api.pavlick.dpdns.org:8443/api/time' }
    $headersPath = Join-Path $lab33Temp 'headers.txt'
    $bodyPath = Join-Path $lab33Temp 'body.json'
    $curlArgs = @('--silent', '--show-error', '--connect-timeout', '10', '--max-time', '15',
        '--dump-header', $headersPath, '--output', $bodyPath, '--write-out', '%{json}', $url)
    $metaText = @(& curl.exe @curlArgs)
    if ($LASTEXITCODE -ne 0) { throw ('curl failed for {0}, exit {1}' -f $Route, $LASTEXITCODE) }
    $meta = ($metaText -join "`n") | ConvertFrom-Json
    $headers = Get-Lab33Headers $headersPath
    $cache = Get-Lab33Header $headers 'cf-cache-status'
    $cfRay = Get-Lab33Header $headers 'cf-ray'
    if ([int]$meta.http_code -ne 200) { throw ('{0}: HTTP {1}; CF-Ray={2}' -f $Route, $meta.http_code, $cfRay) }
    if ((Get-Lab33Header $headers 'content-type') -notmatch 'application/json') { throw "$Route did not return JSON." }
    if ((Get-Lab33Header $headers 'cf-mitigated') -eq 'challenge') { throw "$Route returned a Cloudflare challenge." }
    if ((Get-Lab33Header $headers 'cache-control') -notmatch '(^|[,\s])no-store($|[,\s])') { throw "$Route is missing Cache-Control: no-store." }
    if ($cache -in @('HIT', 'STALE', 'UPDATING', 'REVALIDATED')) { throw "$Route returned a cached response ($cache)." }
    if ($Route -eq 'cloudflare' -and ([string]::IsNullOrWhiteSpace($cfRay) -or [string]$meta.remote_ip -eq '179.253.66.90')) {
        throw 'api must be Proxied (orange cloud) in Cloudflare DNS.'
    }
    if ($Route -eq 'direct' -and (-not [string]::IsNullOrWhiteSpace($cfRay) -or [string]$meta.remote_ip -ne '179.253.66.90')) {
        throw 'origin must be DNS only, pointing to 179.253.66.90. Check DNS or proxy settings.'
    }
    $body = Get-Content -LiteralPath $bodyPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([int]$body.delay_ms -ne 1000 -or [double]$body.processing_ms -lt 900) { throw "$Route did not demonstrate the expected server delay." }
    if ([string]::IsNullOrWhiteSpace([string]$body.request_id) -or $lab33SeenIds.ContainsKey([string]$body.request_id)) {
        throw "$Route returned a missing or repeated request_id."
    }
    $lab33SeenIds[[string]$body.request_id] = $true
    # Do not turn inconsistent curl milestones into a negative physical duration.
    $tcpDerivationValid = ([double]$meta.time_connect -ge [double]$meta.time_namelookup)
    $tcpMs = $null
    if ($tcpDerivationValid) {
        $tcpMs = [Math]::Round(1000 * ([double]$meta.time_connect - [double]$meta.time_namelookup), 3)
    }
    $record = [PSCustomObject][ordered]@{
        timestamp_utc = [DateTime]::UtcNow.ToString('o')
        phase = $Phase; round = $Round; route = $Route; url = $url
        status = [int]$meta.http_code; remote_ip = [string]$meta.remote_ip
        http_version = [string]$meta.http_version
        dns_ms = [Math]::Round(1000 * [double]$meta.time_namelookup, 3)
        connect_ms = [Math]::Round(1000 * [double]$meta.time_connect, 3)
        tcp_ms = $tcpMs; tcp_derivation_valid = $tcpDerivationValid
        tls_ms = [Math]::Round(1000 * ([double]$meta.time_appconnect - [double]$meta.time_connect), 3)
        ttfb_ms = [Math]::Round(1000 * [double]$meta.time_starttransfer, 3)
        total_ms = [Math]::Round(1000 * [double]$meta.time_total, 3)
        server_processing_ms = [double]$body.processing_ms
        cache_status = $cache; cache_control = Get-Lab33Header $headers 'cache-control'
        cf_ray = $cfRay; server_timing = Get-Lab33Header $headers 'server-timing'
        content_encoding = Get-Lab33Header $headers 'content-encoding'
        request_id = [string]$body.request_id; server_time = [string]$body.current_time
    }
    # Use decimal points in CSV, independently of Windows regional settings.
    $csvRecord = [ordered]@{}
    foreach ($property in $record.PSObject.Properties) {
        if ($property.Value -is [double]) { $csvRecord[$property.Name] = $property.Value.ToString('F3', [Globalization.CultureInfo]::InvariantCulture) }
        else { $csvRecord[$property.Name] = $property.Value }
    }
    [PSCustomObject]$csvRecord | Export-Csv -LiteralPath $lab33Csv -NoTypeInformation -Encoding UTF8 -Append
    $lab33Rows.Add($record)
    Write-Host ('{0} {1,2}: {2,-10} HTTP {3}, TTFB={4:N1}ms, total={5:N1}ms, protocol={6}, cache={7}' -f
        $Phase, $Round, $Route, $record.status, $record.ttfb_ms, $record.total_ms, $record.http_version, $cache)
    Start-Sleep -Milliseconds 150
}

# Dot-sourcing defines helpers for offline verification without network requests.
if ($MyInvocation.InvocationName -eq '.') { return }

$null = Get-Command curl.exe -ErrorAction Stop
$lab33CurlVersion = @(& curl.exe --version)
$lab33Temp = Join-Path ([IO.Path]::GetTempPath()) ('university-lab33-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $lab33Temp
$lab33Stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$lab33Csv = Join-Path $PSScriptRoot ('lab33-' + $lab33Stamp + '-requests.csv')
$lab33Json = Join-Path $PSScriptRoot ('lab33-' + $lab33Stamp + '-summary.json')
$lab33Rows = New-Object 'System.Collections.Generic.List[object]'
$lab33SeenIds = @{}
$lab33Failure = $null
$lab33Started = [DateTime]::UtcNow.ToString('o')
Write-Host 'Lab 3.3: dynamic API, direct versus Cloudflare.'
Write-Host 'Each request uses a new curl process/connection. Warmups are excluded from statistics.'
try {
    foreach ($phase in @('warmup', 'measure')) {
        $rounds = $Samples
        if ($phase -eq 'warmup') { $rounds = $Warmup }
        for ($round = 1; $round -le $rounds; $round++) {
            # Alternate order to reduce systematic time/order bias.
            if ($round % 2 -eq 1) { $routes = @('direct', 'cloudflare') }
            else { $routes = @('cloudflare', 'direct') }
            foreach ($route in $routes) { Invoke-Lab33Request $route $phase $round }
        }
    }
} catch {
    $lab33Failure = $_.Exception.Message
    Write-Host ('STOPPED: ' + $lab33Failure) -ForegroundColor Red
} finally {
    Remove-Item -LiteralPath $lab33Temp -Recurse -Force
}
$lab33Results = [ordered]@{}
foreach ($route in @('direct', 'cloudflare')) {
    $selected = @($lab33Rows | Where-Object { $_.phase -eq 'measure' -and $_.route -eq $route })
    $metrics = [ordered]@{ samples = $selected.Count }
    foreach ($metric in @('dns_ms', 'connect_ms', 'tcp_ms', 'tls_ms', 'ttfb_ms', 'total_ms', 'server_processing_ms')) {
        $values = @($selected | ForEach-Object { $_.$metric } | Where-Object { $null -ne $_ })
        $metrics[$metric] = Get-Lab33Stats $values
    }
    $metrics['protocols'] = @($selected | ForEach-Object { $_.http_version } | Select-Object -Unique)
    $metrics['cache_statuses'] = @($selected | ForEach-Object { $_.cache_status } | Select-Object -Unique)
    $lab33Results[$route] = [PSCustomObject]$metrics
}
$lab33Summary = [ordered]@{
    lab = '3.3'; complete = ($null -eq $lab33Failure); failure = $lab33Failure
    started_utc = $lab33Started; finished_utc = [DateTime]::UtcNow.ToString('o')
    client_timezone = [TimeZoneInfo]::Local.Id; curl_version = $lab33CurlVersion
    samples_per_route = $Samples; warmup_rounds = $Warmup
    measurement = 'New curl process/connection per request; no insecure TLS or compression flags. Statistics exclude warmup.'
    csv_path = $lab33Csv; results = [PSCustomObject]$lab33Results
}
$lab33Summary | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $lab33Json -Encoding UTF8
Write-Host ''
foreach ($route in @('direct', 'cloudflare')) {
    $result = $lab33Results[$route]
    if ($result.samples -gt 0) {
        Write-Host ('{0}: n={1}; connect avg={2:N2}ms; TTFB avg={3:N2}ms, median={4:N2}ms, p95={5:N2}ms; total avg={6:N2}ms' -f
            $route, $result.samples, $result.connect_ms.avg, $result.ttfb_ms.avg, $result.ttfb_ms.median, $result.ttfb_ms.p95, $result.total_ms.avg)
    }
}
if (Test-Path -LiteralPath $lab33Csv) { Write-Host ('Saved CSV: ' + $lab33Csv) }
Write-Host ('Saved JSON: ' + $lab33Json)
if ($null -ne $lab33Failure) { exit 1 }
Write-Host 'COMPLETE. Save the console screenshot and both output files.' -ForegroundColor Green
