# TUN throughput, latency and Core CPU (#390): no proxy app, the system proxy,
# then TUN for every stack x MTU x congestion control asked for. Measures only:
# it fails when a configuration cannot carry traffic, never on a slow number.
param(
  [Parameter(Mandatory)][string]$Setup,
  [string]$Out = 'harsh',
  [string]$Stacks = 'gvisor,system,mixed,mips',
  [string]$Mtus = '1500,9000',
  [string]$Congestion = 'cubic,bbr',
  [int]$Rounds = 3,
  [int]$DownMB = 100,
  [int]$UpMB = 25,
  [ValidateSet('direct', 'upstream')][string]$Outbound = 'direct'
)
. (Join-Path $PSScriptRoot 'lib.ps1')
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

$downUrl = "https://speed.cloudflare.com/__down?bytes=$($DownMB * 1MB)"
$upUrl = 'https://speed.cloudflare.com/__up'
$pingUrl = 'https://www.gstatic.com/generate_204'
$upFile = Join-Path $script:work 'upload.bin'
$rows = [System.Collections.Generic.List[object]]::new()

function Get-Median([double[]]$values) {
  $v = @($values | Where-Object { $_ -gt 0 } | Sort-Object)
  if (-not $v.Count) { return 0 }
  if ($v.Count % 2) { $v[[int][math]::Floor($v.Count / 2)] } else { ($v[$v.Count / 2 - 1] + $v[$v.Count / 2]) / 2 }
}

function Get-CoreCpu {
  $p = Get-Process vps2vpnCore -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($p) { $p.TotalProcessorTime.TotalSeconds } else { 0 }
}

function Invoke-Curl([string[]]$curlArgs) {
  $line = (& curl.exe -sS --max-time 90 @curlArgs 2>$null) -join ''
  $f = $line -split ' '
  [pscustomobject]@{ Code = $f[0]; Value = [double]($f[1] -as [double]); Local = $f[2] }
}

function Measure-Ping([string[]]$via, [int]$count) {
  $ms = foreach ($i in 1..$count) {
    $r = Invoke-Curl ($via + @('-o', 'NUL', '-w', '%{http_code} %{time_total}', $pingUrl))
    if ($r.Code -eq '204') { $r.Value * 1000 }
    Start-Sleep -Milliseconds 200
  }
  Get-Median $ms
}

# One configuration: download, upload, idle latency, latency under a download,
# and the Core's CPU over the transfers (percent of one core).
function Measure-Config($label, [string[]]$via) {
  $down = @(); $up = @(); $idle = @(); $loaded = @(); $cpu = @(); $local = ''
  foreach ($round in 1..$Rounds) {
    $idle += Measure-Ping $via 5
    $cpu0 = Get-CoreCpu; $clock = [Diagnostics.Stopwatch]::StartNew()
    $d = Invoke-Curl ($via + @('-o', 'NUL', '-w', '%{http_code} %{speed_download} %{local_ip}', $downUrl))
    $u = Invoke-Curl ($via + @('-o', 'NUL', '-w', '%{http_code} %{speed_upload} %{local_ip}', '--data-binary', "@$upFile", $upUrl))
    $cpu += ((Get-CoreCpu) - $cpu0) / $clock.Elapsed.TotalSeconds * 100
    if ($d.Code -eq '200') { $down += $d.Value * 8 / 1e6; $local = $d.Local }
    if ($u.Code -eq '200') { $up += $u.Value * 8 / 1e6 }
    $bg = Start-Process curl.exe -ArgumentList (@('-sS', '-o', 'NUL', '--max-time', '30') + $via + @($downUrl)) -WindowStyle Hidden -PassThru
    Start-Sleep 1
    $loaded += Measure-Ping $via 5
    if (-not $bg.HasExited) { Stop-Process -Id $bg.Id -Force -ErrorAction SilentlyContinue }
  }
  $row = [pscustomobject]@{
    Config = $label
    DownMbps = [math]::Round((Get-Median $down), 1)
    UpMbps = [math]::Round((Get-Median $up), 1)
    IdleMs = [math]::Round((Get-Median $idle))
    LoadedMs = [math]::Round((Get-Median $loaded))
    CoreCpu = [math]::Round((Get-Median $cpu), 1)
    LocalIp = $local
    Ok = "$($down.Count)/$Rounds down, $($up.Count)/$Rounds up"
  }
  $rows.Add($row)
  "$label`: $($row | ConvertTo-Json -Compress)" | Out-Host
  Check ($down.Count -gt 0) "$label`: the download went through" | Out-Host
  $row
}

# What the Core was given, read back from the config the app wrote.
function Get-Applied {
  $cfg = Join-Path $script:appHome 'config.yaml'
  $text = Get-Content $cfg -Raw -ErrorAction SilentlyContinue
  if ($text -notmatch '(?ms)^tun:\s*\r?\n(.*?)(?=^\S)') { return '?' }
  $tun = $Matches[1]
  (@('stack', 'mtu', 'congestion-controller') | ForEach-Object {
    if ($tun -match "(?m)^\s+$_`:\s*(\S+)") { "$_=$($Matches[1])" }
  }) -join ' '
}

$completed = $false
$failureType = ''
try {
  $bytes = [byte[]]::new($UpMB * 1MB); [Random]::new(390).NextBytes($bytes)
  [IO.File]::WriteAllBytes($upFile, $bytes)

  Start-Upstream $Out
  $match = if ($Outbound -eq 'direct') { 'DIRECT' } else { 'Proxy' }
  Write-Subscription 'sub.yaml' @"
mixed-port: 7890
mode: rule
proxies:
  - {name: ci-upstream, type: http, server: 127.0.0.1, port: $($script:upstreamPort)}
proxy-groups:
  - {name: Proxy, type: select, proxies: [ci-upstream]}
rules:
  - PROCESS-NAME,python.exe,DIRECT
  - MATCH,$match
"@
  Measure-Config 'no proxy app' @() | Out-Null

  Install-App $Setup $Out
  Check (Import-FirstRun) 'subscription imported on first run'
  Set-AppPrefs @{ autoRun = $true; takeover = $false; acceptedDisclaimerVersion = 1 }

  Set-Mode $false $true
  $port = Start-App 'system proxy'
  Measure-Config 'system proxy (mixed port)' @('-x', "http://127.0.0.1:$port") | Out-Null
  Stop-App

  $configs = foreach ($stack in $Stacks -split ',') {
    foreach ($mtu in $Mtus -split ',') {
      # Only mipstack runs its own TCP, so only it takes a congestion control.
      $ccs = if ($stack.Trim() -eq 'mips') { $Congestion -split ',' } else { @('') }
      foreach ($cc in $ccs) { [pscustomobject]@{ Stack = $stack.Trim(); Mtu = [int]$mtu; Cc = "$cc".Trim() } }
    }
  }
  foreach ($conf in $configs) {
    $label = "tun $($conf.Stack) mtu $($conf.Mtu)$(if ($conf.Cc) { " $($conf.Cc)" })"
    Set-Mode $true $false
    Edit-AppConfig {
      param($cfg)
      $p = $cfg.patchClashConfig
      $p.tun | Add-Member -Force stack $conf.Stack
      $override = [ordered]@{ mtu = $conf.Mtu }
      $keys = @('mtu')
      if ($conf.Cc) { $override['congestion-controller'] = $conf.Cc; $keys += 'congestion-controller' }
      $p | Add-Member -Force 'tun-override' ([pscustomobject]$override)
      $p | Add-Member -Force 'tun-override-keys' $keys
    }
    Start-Process $script:exe | Out-Null
    $up = Wait-Until 120 { Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wintun|Meta|vps2vpn' } }
    Check $up "$label`: the virtual adapter is up"
    if ($up) {
      Test-NoProxy $label | Out-Null
      $row = Measure-Config $label @('--noproxy', '*')
      $row | Add-Member Applied (Get-Applied)
    }
    Stop-App
    Wait-Until 30 { -not (Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'vps2vpn' }) } | Out-Null
  }
  Set-Mode $false $true

  $os = (Get-CimInstance Win32_OperatingSystem).Caption
  $cpuName = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
  $table = @(
    "### TUN measurement (#390): $os, $cpuName, outbound $Outbound, median of $Rounds"
    ''
    '| Config | Down Mbit/s | Up Mbit/s | Idle ms | Loaded ms | Core CPU % | Local IP | Applied | Rounds ok |'
    '|---|---:|---:|---:|---:|---:|---|---|---|'
  ) + ($rows | ForEach-Object { "| $($_.Config) | $($_.DownMbps) | $($_.UpMbps) | $($_.IdleMs) | $($_.LoadedMs) | $($_.CoreCpu) | $($_.LocalIp) | $($_.Applied) | $($_.Ok) |" })
  $table | Set-Content (Join-Path $Out 'tun-perf.md') -Encoding utf8
  $rows | ConvertTo-Json | Set-Content (Join-Path $Out 'tun-perf.json') -Encoding utf8
  if ($env:GITHUB_STEP_SUMMARY) { $table | Add-Content $env:GITHUB_STEP_SUMMARY -Encoding utf8 }
  $table | Out-Host

  Uninstall-App
  $completed = $true
} catch {
  $failureType = $_.Exception.GetType().FullName
  throw
} finally {
  Finish -Completed:$completed -FailureType $failureType
}
