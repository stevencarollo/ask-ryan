# Weekly Altos market refresh for the Roundtable Script Vault.
# Chain: scrape Altos -> Supabase -> build market_local.json -> push -> Vercel auto-deploys.
# Then: rebuild commercial comps whenever the LA parcel file is newer than the live comps.
# Registered as Windows scheduled task "Roundtable Weekly Market Refresh" (Mondays 6:00 AM).
# Run by hand any time:  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\weekly_market_refresh.ps1

$FI  = 'C:\Users\Steve Carollo.MiniReem\Desktop\farm-intelligence'
$RT  = 'C:\Users\Steve Carollo.MiniReem\Downloads\ryan-serhant-tool'
$Log = Join-Path $RT 'logs\market_refresh.log'

New-Item -ItemType Directory -Force (Split-Path $Log) | Out-Null
function Say($m) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m"
    Add-Content -Path $Log -Value $line
    Write-Host $line
}

Say '===== weekly market refresh start ====='

# 1) Scrape fresh Altos data into Supabase (~10-15 min, polite 600ms/request)
Set-Location $FI
Say 'scraping Altos -> Supabase...'
# A momentary Supabase outage kills the whole scrape (2026-12-14: died at 250 of
# 635 areas), so give it three tries before settling for what is already stored.
# Every cascade launch force-closes all node.exe processes, which cut this scrape
# off twice on 2026-12-15 - so run it from a copy of node under its own name.
$Node = Join-Path $FI 'node_modules\.altos\altos_scraper.exe'
if (-not (Test-Path $Node)) {
    New-Item -ItemType Directory -Force (Split-Path $Node) | Out-Null
    Copy-Item (Get-Command node.exe).Source $Node
}
foreach ($try in 1..3) {
    & $Node --import tsx scripts/scrape-altos.ts 2>&1 | Select-Object -Last 5 | ForEach-Object { Say "  $_" }
    $scrape = $LASTEXITCODE
    if ($scrape -eq 0) { break }
    Say "WARN: scrape attempt $try of 3 exited $scrape"
    if ($try -lt 3) { Start-Sleep -Seconds 180 }
}
if ($scrape -ne 0) { Say 'WARN: all scrape attempts failed - building from existing Supabase data' }

# 2) Rebuild the static market_local.json the Script Vault fetches
Set-Location $RT
Say 'building market_local.json...'
python scripts\build_market_local.py 2>&1 | ForEach-Object { Say "  $_" }
if ($LASTEXITCODE -ne 0) { Say 'ERROR: build failed - aborting (site keeps last good data)'; exit 1 }

# 3) Commit + push only if the data actually changed (Vercel deploys on push)
git -C $RT add market_local.json
git -C $RT diff --cached --quiet -- market_local.json
if ($LASTEXITCODE -ne 0) {
    $stamp = Get-Date -Format 'yyyy-MM-dd'
    git -C $RT commit -m "chore: weekly Altos market data refresh $stamp" -- market_local.json 2>&1 | ForEach-Object { Say "  $_" }
    git -C $RT push origin main 2>&1 | ForEach-Object { Say "  $_" }
    if ($LASTEXITCODE -eq 0) { Say 'pushed - Vercel will deploy the fresh data' }
    else { Say 'ERROR: push failed - data committed locally, push manually' }
} else {
    Say 'no change in market data this week - nothing to push'
}

# 4) Commercial comps: rebuild only when the LA parcel file has newer sales.
#    The builder refuses to overwrite the live set with a smaller or older one.
$Parcels = 'C:\Users\Steve Carollo.MiniReem\Desktop\mutual\regrid_la_parcels\ca_los_angeles.parquet'
$liveAt  = [DateTimeOffset]::FromUnixTimeSeconds([long](git -C $RT log -1 --format=%ct -- comps/cc_index.json)).LocalDateTime
if (-not (Test-Path $Parcels)) {
    Say 'WARN: LA parcel file not found - comps unchanged'
} elseif ((Get-Item $Parcels).LastWriteTime -le $liveAt) {
    Say "comps already match the latest parcel file (live build $($liveAt.ToString('yyyy-MM-dd'))) - nothing to do"
} else {
    Say 'rebuilding commercial comps...'
    python -W ignore scripts\build_commercial_comps.py 2>&1 | ForEach-Object { Say "  $_" }
    if ($LASTEXITCODE -ne 0) {
        Say 'ERROR: comps build failed - restoring the live version'
        git -C $RT checkout -- comps
    } else {
        $stamp = Get-Date -Format 'yyyy-MM-dd'
        git -C $RT add comps
        git -C $RT commit -m "data(comps): weekly commercial comps refresh $stamp" -- comps 2>&1 | Select-Object -First 2 | ForEach-Object { Say "  $_" }
        git -C $RT push origin main 2>&1 | ForEach-Object { Say "  $_" }
        if ($LASTEXITCODE -eq 0) { Say 'comps pushed - Vercel will deploy' }
        else { Say 'ERROR: comps push failed - committed locally, push manually' }
    }
}

Say '===== weekly market refresh done ====='
