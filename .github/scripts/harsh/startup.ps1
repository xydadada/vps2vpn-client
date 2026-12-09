# How long from starting vps2vpn until a page loads through it (#392):
# cold and warm starts, a small and a large subscription, system proxy and
# TUN. The app's own segment times come from VPS2VPN_UI_TRACE.
param([Parameter(Mandatory)][string]$Setup, [string]$Out = 'harsh', [int]$Runs = 3)
. (Join-Path $PSScriptRoot 'lib.ps1')
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$trace = Join-Path $Out 'startup-trace.txt'
$env:VPS2VPN_UI_TRACE = $trace

function Write-LargeSubscription($name, [int]$count) {
  $rules = 1..$count | ForEach-Object { "  - DOMAIN-SUFFIX,ci-$_.example.com,DIRECT" }
  Write-Subscription $name (@"
mixed-port: 7890
mode: rule
proxies:
  - {name: ci-upstream, type: http, server: 127.0.0.1, port: $($script:upstreamPort)}
proxy-groups:
  - {name: Proxy, type: select, proxies: [ci-upstream]}
rules:
  - PROCESS-NAME,python.exe,DIRECT
"@ + "`n" + ($rules -join "`n") + "`n  - MATCH,Proxy`n")
}

function Get-Marks([int]$from) {
  $marks = [ordered]@{}
  if (-not (Test-Path $trace)) { return $marks }
  Get-Content $trace | Select-Object -Skip $from | ForEach-Object {
    if ($_ -match ' startup (\S+) (\d+)ms$') { $marks[$Matches[1]] = [int]$Matches[2] }
  }
  $marks
}

$results = [System.Collections.Generic.List[object]]::new()
function Measure-Start($label, [bool]$tun) {
  Stop-App
  $from = if (Test-Path $trace) { @(Get-Content $trace).Count } else { 0 }
  $clock = [Diagnostics.Stopwatch]::StartNew()
  Start-Process $script:exe | Out-Null
  $script:listenAt = $null
  $online = Wait-OnlineSeconds $clock $tun 120 {
    if (-not $script:listenAt -and (Get-ListenerName (Get-AppPort)) -eq 'vps2vpnCore') { $script:listenAt = $clock.Elapsed.TotalSeconds }
  }
  $marks = Get-Marks $from
  $row = [ordered]@{
    run = $label
    listenS = if ($script:listenAt) { [math]::Round($script:listenAt, 1) } else { '' }
    onlineS = if ($null -ne $online) { [math]::Round($online, 1) } else { '' }
  }
  foreach ($k in 'bootstrapped', 'window-shown', 'core-connected', 'config-applied') {
    $row["$k ms"] = if ($marks.Contains($k)) { $marks[$k] } else { '' }
  }
  $results.Add([pscustomobject]$row)
  Check ($null -ne $online) "$label`: a page loads through vps2vpn within 120 s ($($row.onlineS) s)" | Out-Host
}

$completed = $false
$failureType = ''
try {
  Start-Upstream $Out
  Install-App $Setup $Out
  Check (Import-FirstRun) 'subscription imported on first run'
  Set-AppPrefs @{ autoRun = $true; takeover = $false; acceptedDisclaimerVersion = 1 }
  Set-Mode $false $true
  Measure-Start 'first start, small subscription, system proxy' $false
  foreach ($i in 1..$Runs) { Measure-Start "warm start $i, small subscription, system proxy" $false }
  Set-Mode $true $false
  foreach ($i in 1..$Runs) { Measure-Start "start $i, small subscription, TUN" $true }
  Stop-App

  Write-LargeSubscription 'large.yaml' 8000
  Remove-Item $script:appHome -Recurse -Force -ErrorAction SilentlyContinue
  Check (Import-FirstRun "http://127.0.0.1:$($script:subPort)/large.yaml") 'large subscription (8000 inline rules) imported'
  Set-AppPrefs @{ autoRun = $true; takeover = $false; acceptedDisclaimerVersion = 1 }
  Set-Mode $false $true
  foreach ($i in 1..$Runs) { Measure-Start "start $i, large subscription, system proxy" $false }
  Set-Mode $true $false
  Measure-Start 'start, large subscription, TUN' $true
  Stop-App

  $results | Export-Csv (Join-Path $Out 'startup.csv') -NoTypeInformation
  $results | Format-Table -AutoSize | Out-String -Width 240 | Out-Host
  Write-SummaryTable 'Startup to online (#392)' $results
  Set-Mode $false $true
  Uninstall-App
  Test-NothingLeft 'after uninstall'
  $completed = $true
} catch {
  $failureType = $_.Exception.GetType().FullName
  throw
} finally {
  Remove-Item Env:VPS2VPN_UI_TRACE -ErrorAction SilentlyContinue
  Finish -Completed:$completed -FailureType $failureType
}
