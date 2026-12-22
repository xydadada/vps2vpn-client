# Runs recovery.ps1 outside the runner's own job (#523). With the network card
# off for 60 s under TUN, the runner cancels the running step before the result
# is in. The test must outlive that: "start" launches it on its own console with
# no RUNNER_TRACKING_ID, and "follow" (also run with always()) prints its log.
param(
  [Parameter(Mandatory)][ValidateSet('start', 'run', 'follow')][string]$Action,
  [string]$Setup,
  [string]$Out,
  [string]$Scenario = 'all',
  [int]$Minutes = 15
)
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw 'CI only' }
$dir = Join-Path $env:RUNNER_TEMP 'harsh-detached'
$log = Join-Path $dir 'output.log'
$code = Join-Path $dir 'exit-code.txt'

switch ($Action) {
  'start' {
    New-Item -ItemType Directory -Force $dir, $Out | Out-Null
    $env:RUNNER_TRACKING_ID = ''
    $env:GITHUB_STEP_SUMMARY = Join-Path $dir 'summary.md'
    $arguments = '-NoProfile', '-File', "`"$PSCommandPath`"", '-Action', 'run', '-Setup', "`"$((Resolve-Path $Setup).Path)`"",
      '-Out', "`"$((Resolve-Path $Out).Path)`"", '-Scenario', $Scenario
    $p = Start-Process pwsh -ArgumentList $arguments -WindowStyle Hidden -PassThru
    "started pid $($p.Id)"
  }
  'run' {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'recovery.ps1') -Setup $Setup -Out $Out -Scenario $Scenario *> $log
    Set-Content $code $LASTEXITCODE
  }
  'follow' {
    $shown = 0
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
      $done = Test-Path $code
      $lines = @(Get-Content $log -ErrorAction SilentlyContinue)
      if ($lines.Count -gt $shown) { $lines[$shown..($lines.Count - 1)]; $shown = $lines.Count }
      if (-not $done) { Start-Sleep 2 }
    } while (-not $done -and $clock.Elapsed.TotalMinutes -lt $Minutes)
    if (-not $done) { throw "no result after $Minutes minutes" }
    $result = [int](Get-Content $code)
    "recovery ($Scenario) exit code $result"
    exit $result
  }
}
