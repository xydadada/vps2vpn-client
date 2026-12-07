# TUN on Windows, and the IPC host check a privileged Core runs (#299, #335,
# #368). A release gate in e2e.yaml: the hand test #335 asked for, run on a
# throwaway runner instead of a developer PC.
#
#  1. TUN: the Helper runs the Core as SYSTEM, the adapter comes up and a
#     request with no proxy setting goes out through vps2vpn.
#  2. A forged host: an elevated Core started on a pipe served by a program
#     that is not installed beside it exits with the refusal and never serves.
#     The same program copied beside the Core is accepted (the control: the
#     refusal is about the host, not the pipe or the runner).
param([Parameter(Mandatory)][string]$Setup, [string]$Out = 'harsh')
. (Join-Path $PSScriptRoot 'lib.ps1')
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$core = Join-Path $script:dir 'vps2vpnCore.exe'

# A pipe server that waits for one client and holds the connection until the
# client goes away or 30 s pass. Compiled with the .NET Framework compiler
# every Windows runner has, so it is a program of its own (pwsh.exe is not).
$hostSource = @'
using System;
using System.IO.Pipes;
class FakeHost {
  static int Main(string[] args) {
    using (var pipe = new NamedPipeServerStream(args[0], PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous)) {
      var wait = pipe.WaitForConnectionAsync();
      if (!wait.Wait(TimeSpan.FromSeconds(30))) { Console.WriteLine("no client"); return 2; }
      Console.WriteLine("client connected");
      var buffer = new byte[4096];
      var started = DateTime.UtcNow;
      while ((DateTime.UtcNow - started).TotalSeconds < 30) {
        var read = pipe.ReadAsync(buffer, 0, buffer.Length);
        if (!read.Wait(TimeSpan.FromSeconds(30 - (DateTime.UtcNow - started).TotalSeconds))) break;
        if (read.Result == 0) { Console.WriteLine("client left after " + (int)(DateTime.UtcNow - started).TotalMilliseconds + " ms"); return 0; }
      }
      Console.WriteLine("client still connected");
      return 0;
    }
  }
}
'@

function New-FakeHost($dir) {
  New-Item -ItemType Directory -Force $dir | Out-Null
  $src = Join-Path $dir 'fakehost.cs'
  $exe = Join-Path $dir 'vps2vpn-fakehost.exe'
  Set-Content $src $hostSource -Encoding utf8
  $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
  & $csc /nologo /target:exe "/out:$exe" $src | Out-Host
  if ($LASTEXITCODE -or -not (Test-Path $exe)) { throw "csc could not build the fake IPC host (exit $LASTEXITCODE)" }
  $exe
}

# Starts the host on a fresh pipe, then the installed Core against it. Returns
# whether the Core was still serving after 10 s, its exit code and stderr.
function Test-Host($hostExe, $what) {
  $name = "vps2vpn-ci-$([guid]::NewGuid().ToString('N'))"
  $hostOut = Join-Path $Out "$what-host.txt"
  $coreErr = Join-Path $Out "$what-core-stderr.txt"
  $coreOut = Join-Path $Out "$what-core-stdout.txt"
  $pipe = "\\.\pipe\$name"
  $h = Start-Process $hostExe -ArgumentList $name -RedirectStandardOutput $hostOut -PassThru
  $script:started.Add($h)
  Check (Wait-Until 10 { [System.IO.Directory]::GetFiles('\\.\pipe\') -contains $pipe }) "$what`: the host's pipe exists" | Out-Host
  $c = Start-Process $core -ArgumentList $pipe -RedirectStandardError $coreErr -RedirectStandardOutput $coreOut -PassThru
  $null = $c.Handle
  $script:started.Add($c)
  $exited = Wait-Until 10 { $c.HasExited }
  $code = if ($exited) { $c.ExitCode } else { $null }
  if (-not $exited) { Stop-Process -Id $c.Id -Force -ErrorAction SilentlyContinue }
  $h.WaitForExit(35000) | Out-Null
  if (-not $h.HasExited) { Stop-Process -Id $h.Id -Force -ErrorAction SilentlyContinue }
  $err = (Get-Content $coreErr -Raw -ErrorAction SilentlyContinue)
  "$what`: Core exited=$exited code=$code stderr=$("$err".Trim())" | Out-Host
  "$what`: host said $((Get-Content $hostOut -ErrorAction SilentlyContinue) -join ' / ')" | Out-Host
  @{ Serving = -not $exited; Code = $code; Err = "$err" }
}

$completed = $false
$failureType = ''
$beside = $null
try {
  $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  Check $elevated 'the runner shell is elevated, so a Core it starts is a privileged Core'

  Start-Upstream $Out
  Install-App $Setup $Out
  Check (Test-Path $core) 'vps2vpnCore.exe is installed beside the app'
  Check (Import-FirstRun) 'subscription imported on first run'
  Set-AppPrefs @{ autoRun = $true; takeover = $false; acceptedDisclaimerVersion = 1 }

  # --- 1. TUN through the Helper's SYSTEM Core ---
  Set-Mode $true $false
  Start-Process $script:exe | Out-Null
  $sys = Wait-Until 120 { Get-Process vps2vpnCore -IncludeUserName -ErrorAction SilentlyContinue | Where-Object UserName -match 'SYSTEM' }
  Check $sys 'tun: the Helper runs the Core as SYSTEM (it passed the IPC host check)'
  Check ((Get-Service vps2vpnHelperService -ErrorAction SilentlyContinue).Status -eq 'Running') 'tun: the Helper service runs'
  $adapter = Wait-Until 60 { Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'Wintun|Meta|vps2vpn' } }
  Check $adapter 'tun: the virtual adapter is up'
  Check (Test-NoProxy 'tun') 'tun: the request with no proxy went out through vps2vpn'
  Test-AppAlive 'tun'
  Stop-App
  Check (Wait-Until 30 { -not (Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'vps2vpn' }) }) 'tun: the adapter goes away when vps2vpn stops'
  Set-Mode $false $true

  # --- 2. the IPC host check ---
  $fake = New-FakeHost (Join-Path $script:work 'fakehost')
  $r = Test-Host $fake 'forged host'
  Check (-not $r.Serving -and $r.Code -eq 1) "forged host: the Core exits with code 1 instead of serving (exit code $($r.Code))"
  Check ($r.Err -match 'not the app installed beside this Core') 'forged host: the Core says the host is not the app installed beside it'

  $beside = Join-Path $script:dir 'vps2vpn-fakehost.exe'
  Copy-Item $fake $beside -Force
  $r = Test-Host $beside 'host beside the Core'
  Check $r.Serving "control: the same host installed beside the Core is accepted and served (exit code $($r.Code), stderr: $($r.Err.Trim()))"
  Remove-Item $beside -Force -ErrorAction SilentlyContinue
  $beside = $null

  Uninstall-App
  Test-NothingLeft 'after uninstall'
  $completed = $true
} catch {
  $failureType = $_.Exception.GetType().FullName
  throw
} finally {
  if ($beside) { Get-Process vps2vpn-fakehost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Remove-Item $beside -Force -ErrorAction SilentlyContinue }
  Finish -Completed:$completed -FailureType $failureType
}
