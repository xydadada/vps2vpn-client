# Temporary leak hunt (not for merge): a profile build of vps2vpn, connected,
# through idle, minimized, hidden and core-restart phases, sampling process
# memory and the Dart VM's own heap numbers through the VM service.
param([Parameter(Mandatory)][string]$AppExe, [string]$Out = 'leak', [ValidateSet('minimized', 'visible', 'hidden', 'toggling')][string]$Scenario = 'minimized')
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
  # Steady traffic like a browser left open: the probe, a few real sites, and
  # names that fail (errors, logs, DNS entries).
  $urls = @($script:probeUrl, 'https://www.microsoft.com/', 'https://github.com/', 'https://www.cloudflare.com/')
  $traffic = Start-Tracked 'powershell' @('-NoProfile', '-Command',
    "`$u = @('$($urls -join "','")'); while (`$true) { foreach (`$x in `$u) { & curl.exe -s -o NUL --max-time 20 -x http://127.0.0.1:$port `$x }; & curl.exe -s -o NUL --max-time 5 -x http://127.0.0.1:$port ('https://ci-' + (Get-Random) + '.example.com/'); Start-Sleep 2 }")

  function Phase($name) {
    Set-Content (Join-Path $Out 'phase.txt') $name
    "== phase $name at $(Get-Date -Format HH:mm:ss)"
    Start-Sleep 5
  }
  function Toggle($minutes) {
    $end = (Get-Date).AddMinutes($minutes)
    while ((Get-Date) -lt $end) {
      [LeakWin]::ShowWindow($hwnd, 9) | Out-Null; Start-Sleep 20
      [LeakWin]::ShowWindow($hwnd, 6) | Out-Null; Start-Sleep 20
      [LeakWin]::ShowWindow($hwnd, 9) | Out-Null; Start-Sleep 10
      [LeakWin]::ShowWindow($hwnd, 0) | Out-Null; Start-Sleep 20
    }
  }

  # One window state for about an hour, then a short toggle and the end.
  Phase 'visible'; [LeakWin]::ShowWindow($hwnd, 9) | Out-Null; Start-Sleep 300
  switch ($Scenario) {
    'minimized' { Phase 'minimized'; [LeakWin]::ShowWindow($hwnd, 6) | Out-Null; Start-Sleep 3300 }
    'hidden' { Phase 'hidden'; [LeakWin]::ShowWindow($hwnd, 0) | Out-Null; Start-Sleep 3300 }
    'toggling' { Phase 'toggle'; Toggle 55 }
    default { Phase 'visible-long'; Start-Sleep 3300 }
  }
  Phase 'toggling'; Toggle 5
  Test-Through $port 'leak late'
  Phase 'visible-end'
  [LeakWin]::ShowWindow($hwnd, 9) | Out-Null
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
