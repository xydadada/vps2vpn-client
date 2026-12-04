# Tells GitHub whether the owner's laptop runner can take a job right now.
#
# Task Scheduler runs this every 2 minutes as the owner (whose `gh` is signed in), only while the laptop is
# awake. It writes the repository variable LAPTOP_SEEN = "<unix time> <online|offline> <idle|busy>".
# verify.yaml's `where` job sends the laptop legs to GitHub-hosted runners when that value is older than
# 6 minutes (laptop asleep or away) or says offline (runner service stopped), so nothing queues for a
# laptop that is not there. The watchdog job in verify.yaml covers the minutes between two beats.
#
# Install (once, as the owner):  powershell -ExecutionPolicy Bypass -File install-heartbeat.ps1
param([string[]]$Repos = @('xydadada/vps2vpn-client'))
$ErrorActionPreference = 'Stop'

foreach ($repo in $Repos) {
    $list = gh api "repos/$repo/actions/runners" | ConvertFrom-Json
    if ($LASTEXITCODE) { throw "gh api failed for $repo" }
    $mine = @($list.runners | Where-Object { $_.labels.name -contains 'vps2vpn-laptop' })
    $online = @($mine | Where-Object { $_.status -eq 'online' })
    $state = if ($online.Count) { 'online' } else { 'offline' }
    $busy = if ($online.Count -and -not @($online | Where-Object { -not $_.busy }).Count) { 'busy' } else { 'idle' }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    gh variable set LAPTOP_SEEN --repo $repo --body "$now $state $busy" | Out-Null
    if ($LASTEXITCODE) { throw "gh variable set failed for $repo" }
}
