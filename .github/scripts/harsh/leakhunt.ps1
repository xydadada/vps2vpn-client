# Temporary leak hunt (not for merge): a profile build of vps2vpn, connected,
# through idle, minimized, hidden and core-restart phases, sampling process
# memory and the Dart VM's own heap numbers through the VM service.
param([Parameter(Mandatory)][string]$AppExe, [string]$Out = 'leak', [int]$PhaseMinutes = 12)
. (Join-Path $PSScriptRoot 'lib.ps1')
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$script:exe = $AppExe
$script:appOut = $Out

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class LeakWin {
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
}
'@

$env:FLUTTER_ENGINE_SWITCHES = '2'
$env:FLUTTER_ENGINE_SWITCH_1 = 'vm-service-port=8181'
$env:FLUTTER_ENGINE_SWITCH_2 = 'disable-service-auth-codes'

$completed = $false
try {
  Start-Upstream $Out
  Check (Import-FirstRun) 'subscription imported on first run'
  Set-AppPrefs @{ autoRun = $true; takeover = $false; acceptedDisclaimerVersion = 1 }
  Set-Mode $false $true
  $port = Start-App 'leak'
  Test-Through $port 'leak start'
  Start-Sleep 20
  $app = Get-Process vps2vpn | Select-Object -First 1
  $hwnd = $app.MainWindowHandle
  "window handle $hwnd"

  $sampler = Start-Tracked 'python' @('-I', (Join-Path $PSScriptRoot 'leak_sampler.py'), $Out, "$($app.Id)")
  $traffic = Start-Tracked 'powershell' @('-NoProfile', '-Command',
    "while (`$true) { 1..4 | % { & curl.exe -s -o NUL --max-time 20 -x http://127.0.0.1:$port $($script:probeUrl) }; Start-Sleep 2 }")

  function Phase($name) {
    Set-Content (Join-Path $Out 'phase.txt') $name
    "== phase $name at $(Get-Date -Format HH:mm:ss)"
    Start-Sleep 5
  }
  $span = $PhaseMinutes * 60

  Phase 'visible'
  [LeakWin]::ShowWindow($hwnd, 9) | Out-Null
  Start-Sleep $span

  Phase 'minimized'
  [LeakWin]::ShowWindow($hwnd, 6) | Out-Null
  Start-Sleep $span

  Phase 'hidden'
  [LeakWin]::ShowWindow($hwnd, 0) | Out-Null
  Start-Sleep $span

  Phase 'toggling'
  $end = (Get-Date).AddSeconds($span)
  while ((Get-Date) -lt $end) {
    [LeakWin]::ShowWindow($hwnd, 9) | Out-Null; Start-Sleep 20
    [LeakWin]::ShowWindow($hwnd, 6) | Out-Null; Start-Sleep 20
    [LeakWin]::ShowWindow($hwnd, 9) | Out-Null; Start-Sleep 10
    [LeakWin]::ShowWindow($hwnd, 0) | Out-Null; Start-Sleep 20
  }

  Phase 'core-restarts'
  [LeakWin]::ShowWindow($hwnd, 9) | Out-Null
  $end = (Get-Date).AddSeconds($span)
  $kills = 0
  while ((Get-Date) -lt $end) {
    Get-Process vps2vpnCore -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $kills++
    Start-Sleep 90
  }
  "core killed $kills times"
  Phase 'visible-end'
  Start-Sleep 120
  Phase 'done'
  Start-Sleep 70
  Test-AppAlive 'leak end'
  $completed = $true
} catch {
  "ERROR $($_.Exception.Message)"
} finally {
  Finish $completed
}
