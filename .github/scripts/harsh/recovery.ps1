# How long vps2vpn takes to carry traffic again after the network or its own
# processes go away (#391): the Core killed or frozen (as in sleep), the UI
# killed (its IPC gone), the network card off for 10 s and for 60 s, the DNS
# server changed, the clock jumped. Each row: seconds until a request goes
# through again, the system proxy left behind, and whether the window answers.
# A runner cannot sleep; freezing the Core for 60 s stands in for it.
param(
  [Parameter(Mandatory)][string]$Setup,
  [string]$Out = 'harsh',
  [ValidateSet('all', 'tun', 'upstream')][string]$Scenario = 'all'
)
. (Join-Path $PSScriptRoot 'lib.ps1')
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CiFreeze {
  [DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr h);
  [DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr h);
}
'@

$results = [System.Collections.Generic.List[object]]::new()
function Measure-Recovery($event, [bool]$tun, [scriptblock]$break, [scriptblock]$restore = {}) {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $script:outage = $null
  try { & $break } finally { & $restore }
  $clock.Restart()
  $seconds = Wait-OnlineSeconds $clock $tun 120
  $state = Get-ProxyState
  $app = Get-Process vps2vpn -ErrorAction SilentlyContinue | Select-Object -First 1
  $results.Add([pscustomobject][ordered]@{
    mode = if ($tun) { 'TUN' } else { 'system proxy' }
    event = $event
    recoverS = if ($null -ne $seconds) { [math]::Round($seconds, 1) } else { 'never' }
    proxy = $state
    window = if ($app -and $app.Responding) { 'answers' } else { 'NO' }
    note = "$script:outage"
  })
  Check ($null -ne $seconds) "$event ($(if ($tun) { 'TUN' } else { 'system proxy' })): traffic flows again within 120 s" | Out-Host
  Check ($state -notmatch '^STALE') "$event`: the system proxy is not left pointing at a dead port ($state)" | Out-Host
  Check ($app -and $app.Responding) "$event`: the window answers" | Out-Host
}

function Set-Lan([bool]$up) {
  if ($up) {
    Enable-NetAdapter -Name $script:nic.Name -Confirm:$false
    Wait-Until 60 { (Get-NetAdapter -Name $script:nic.Name).Status -eq 'Up' } | Out-Null
  } else {
    Disable-NetAdapter -Name $script:nic.Name -Confirm:$false
  }
}

function Test-UpstreamOutage {
  Measure-Recovery 'loopback upstream off 60 s' $true {
    $script:upstreamProcess.Kill()
    if (-not $script:upstreamProcess.WaitForExit(5000)) { throw 'CI upstream did not exit' }
    foreach ($delay in 0, 60) {
      Start-Sleep -Seconds $delay
      Check (-not (Get-Listener $script:upstreamPort)) "CI upstream is down at $delay s"
      $code = & curl.exe -s -o NUL -w '%{http_code}' --max-time 5 --noproxy '*' $script:probeUrl
      Check ($LASTEXITCODE -ne 0 -and $code -eq '000') "TUN request fails while the upstream is down at $delay s"
    }
  } {
    Start-UpstreamProxy
    Check (Wait-Until 20 { (Get-Listener $script:upstreamPort).OwningProcess -eq $script:upstreamProcess.Id }) 'CI upstream listens again'
  }
}

function Invoke-Scenarios([bool]$tun) {
  Measure-Recovery 'Core killed' $tun {
    Get-Process vps2vpnCore -ErrorAction SilentlyContinue | Stop-Process -Force
  }
  Measure-Recovery 'Core frozen 60 s (sleep stand-in)' $tun {
    $script:frozen = @(Get-Process vps2vpnCore -ErrorAction SilentlyContinue)
    foreach ($p in $script:frozen) { [void][CiFreeze]::NtSuspendProcess($p.Handle) }
    Start-Sleep 60
  } {
    foreach ($p in $script:frozen) { [void][CiFreeze]::NtResumeProcess($p.Handle) }
  }
  Measure-Recovery 'network card off 10 s' $tun { Set-Lan $false; Start-Sleep 10 } { Set-Lan $true }
  Measure-Recovery 'network card off 60 s' $tun { Set-Lan $false; Start-Sleep 60 } { Set-Lan $true }
  if ($tun) { return }
  Measure-Recovery 'UI killed, then started again (IPC gone)' $tun {
    Get-Process vps2vpn -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 5
    $alone = & curl.exe -s -o NUL -w '%{http_code}' --max-time 5 -x "http://127.0.0.1:$(Get-AppPort)" $script:probeUrl
    $script:outage = "while the UI was gone: Core $(if (Get-Process vps2vpnCore -ErrorAction SilentlyContinue) { 'running' } else { 'gone' }), request $alone, proxy $(Get-ProxyState)"
    Start-Process $script:exe | Out-Null
  }
  Measure-Recovery 'DNS server changed' $tun {
    $script:dns = (Get-DnsClientServerAddress -InterfaceIndex $script:nic.ifIndex -AddressFamily IPv4).ServerAddresses
    Set-DnsClientServerAddress -InterfaceIndex $script:nic.ifIndex -ServerAddresses 1.1.1.1, 8.8.8.8
    Clear-DnsClientCache
  }
  if ($script:dns) { Set-DnsClientServerAddress -InterfaceIndex $script:nic.ifIndex -ServerAddresses $script:dns } else { Set-DnsClientServerAddress -InterfaceIndex $script:nic.ifIndex -ResetServerAddresses }
  Measure-Recovery 'clock jumped 2 h ahead' $tun { Set-Date (Get-Date).AddHours(2) | Out-Null }
  Set-Date (Get-Date).AddHours(-2) | Out-Null
  & w32tm /resync /force 2>$null | Out-Null
}

$completed = $false
$failureType = ''
try {
  Start-Upstream $Out
  Install-App $Setup $Out
  Check (Import-FirstRun) 'subscription imported on first run'
  Set-AppPrefs @{ autoRun = $true; takeover = $false; acceptedDisclaimerVersion = 1 }
  $script:nic = Get-LanAdapter
  "network card: $($script:nic.Name)"

  if ($Scenario -eq 'all') {
    Set-Mode $false $true
    $port = Start-App 'system proxy'
    Test-Through $port 'system proxy'
    Invoke-Scenarios $false
    Stop-App
  }

  Set-Mode $true $false
  Start-Process $script:exe | Out-Null
  $clock = [Diagnostics.Stopwatch]::StartNew()
  Check ($null -ne (Wait-OnlineSeconds $clock $true 120)) 'tun: vps2vpn carries traffic' | Out-Host
  if ($Scenario -eq 'upstream') {
    Test-UpstreamOutage
  } else {
    Invoke-Scenarios $true
  }
  Stop-App

  $results | Export-Csv (Join-Path $Out 'recovery.csv') -NoTypeInformation
  $results | Format-Table -AutoSize | Out-String -Width 240 | Out-Host
  Write-SummaryTable 'Recovery after things go wrong (#391)' $results
  Set-Mode $false $true
  Uninstall-App
  Test-NothingLeft 'after uninstall'
  $completed = $true
} catch {
  $failureType = $_.Exception.GetType().FullName
  throw
} finally {
  if ($script:nic -and (Get-NetAdapter -Name $script:nic.Name -ErrorAction SilentlyContinue).Status -ne 'Up') {
    Enable-NetAdapter -Name $script:nic.Name -Confirm:$false -ErrorAction SilentlyContinue
  }
  if ($script:frozen) { foreach ($p in $script:frozen) { [void][CiFreeze]::NtResumeProcess($p.Handle) } }
  Finish -Completed:$completed -FailureType $failureType
}
