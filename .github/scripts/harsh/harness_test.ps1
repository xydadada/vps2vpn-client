param([string]$Scenario = '', [string]$SourceRoot = $PSScriptRoot)
$ErrorActionPreference = 'Stop'

function Read-Script($Path) {
  $parseErrors = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$parseErrors)
  if ($parseErrors) { throw ($parseErrors.Message -join '; ') }
  $ast
}

$library = Read-Script (Join-Path $SourceRoot 'lib.ps1')
function Get-Definition($Name) {
  $node = $library.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
  if (-not $node) { throw "Missing function $Name" }
  $node.Extent.Text
}

# Import only these function definitions. Dot-sourcing lib.ps1 would change the host.
foreach ($name in 'Check', 'Note', 'Finish') {
  . ([scriptblock]::Create((Get-Definition $name)))
}
if ($Scenario) {
  $script:failures = [System.Collections.Generic.List[string]]::new()
  $script:notes = [System.Collections.Generic.List[string]]::new()
  $script:started = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
  function Get-Process { param($Name, $ErrorAction) }
  function Stop-Process { param($Id, [switch]$Force, $ErrorAction) }
  function Copy-AppLogs {}
  switch ($Scenario) {
    'completed' {
      Check $true 'synthetic check'
      Note 'optional fixture was not executed'
      Finish -Completed:$true
    }
    'failed' {
      Check $false 'synthetic assertion'
      Finish -Completed:$true
    }
    'aborted' {
      $completed = $false
      $failureType = ''
      try { throw 'synthetic setup failure' } catch {
        $failureType = $_.Exception.GetType().FullName
        throw
      } finally { Finish -Completed:$completed -FailureType $failureType }
    }
    'private' {
      $failureType = ''
      try {
        throw [InvalidOperationException]::new('https://example.com/sub/REDACTED_PRIVACY_SENTINEL at C:\Users\REDACTED_USER\config.yaml')
      } catch {
        $failureType = $_.Exception.GetType().FullName
        throw
      } finally { Finish -Completed:$false -FailureType $failureType }
    }
    'unspecified' { Finish }
    default { throw "Unknown scenario $Scenario" }
  }
  exit 0
}

$testFailures = [System.Collections.Generic.List[string]]::new()
$passed = 0
function Run-Test($Name, [scriptblock]$Body) {
  try { & $Body; "PASS  $Name"; $script:passed++ } catch {
    "FAIL  $Name`: $($_.Exception.Message)"
    $script:testFailures.Add($Name)
  }
}
function Assert-That($Value, $Message) {
  if (-not $Value) { throw $Message }
}
function Run-Scenario($Name) {
  $start = [Diagnostics.ProcessStartInfo]::new()
  $start.FileName = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
  $start.UseShellExecute = $false
  $start.RedirectStandardOutput = $true
  $start.RedirectStandardError = $true
  foreach ($argument in @('-NoLogo', '-NoProfile', '-File', $PSCommandPath, '-Scenario', $Name, '-SourceRoot', $SourceRoot)) {
    $start.ArgumentList.Add($argument)
  }
  $process = [Diagnostics.Process]::Start($start)
  $output = $process.StandardOutput.ReadToEndAsync()
  $errors = $process.StandardError.ReadToEndAsync()
  if (-not $process.WaitForExit(10000)) {
    $process.Kill($true)
    throw 'mock child exceeded its deadline'
  }
  $result = @{ Code = $process.ExitCode; Text = $output.Result + $errors.Result }
  $process.Dispose()
  $result
}

Run-Test 'a completed run preserves skipped notes and reports only executed checks' {
  $result = Run-Scenario 'completed'
  Assert-That ($result.Code -eq 0) $result.Text
  Assert-That ($result.Text -match 'optional fixture was not executed') 'missing note'
  Assert-That ($result.Text -match 'all executed checks passed') 'missing qualified success'
}
Run-Test 'failed assertions cannot report success' {
  $result = Run-Scenario 'failed'
  Assert-That ($result.Code -ne 0) 'failed assertion returned success'
  Assert-That ($result.Text -notmatch 'all (executed )?checks passed') 'false success summary'
}
Run-Test 'an exception reports its type and cannot report success' {
  $result = Run-Scenario 'aborted'
  Assert-That ($result.Code -ne 0) 'aborted script returned success'
  Assert-That ($result.Text -match 'System.Management.Automation.RuntimeException') 'exception type missing'
  Assert-That ($result.Text -notmatch 'synthetic setup failure') 'exception message was logged'
  Assert-That ($result.Text -notmatch 'all (executed )?checks passed') 'false success summary'
}
Run-Test 'exception URLs and local paths do not enter the summary' {
  $result = Run-Scenario 'private'
  Assert-That ($result.Code -ne 0) 'private exception returned success'
  Assert-That ($result.Text -match 'System.InvalidOperationException') 'exception type missing'
  Assert-That ($result.Text -notmatch 'REDACTED_|example\.com|config\.yaml') 'private exception details were logged'
}
Run-Test 'an unspecified completion state fails closed' {
  $result = Run-Scenario 'unspecified'
  Assert-That ($result.Code -ne 0) 'missing completion state returned success'
  Assert-That ($result.Text -notmatch 'all (executed )?checks passed') 'false success summary'
}

foreach ($case in @(
  @{ Name = 'target pressure'; Exit = 0; Free = 150MB; Accepted = $true },
  @{ Name = 'lower pressure bound'; Exit = 0; Free = 50MB; Accepted = $true },
  @{ Name = 'upper pressure bound'; Exit = 0; Free = 200MB; Accepted = $true },
  @{ Name = 'fsutil failure'; Exit = 1; Free = 150MB; Accepted = $false },
  @{ Name = 'pressure was not created'; Exit = 0; Free = 4GB; Accepted = $false },
  @{ Name = 'disk below safe fixture floor'; Exit = 0; Free = 49MB; Accepted = $false }
)) {
  Run-Test $case.Name {
    . ([scriptblock]::Create((Get-Definition 'Assert-LowDiskFixture')))
    $accepted = $true
    try { Assert-LowDiskFixture $case.Exit $case.Free } catch { $accepted = $false }
    Assert-That ($accepted -eq $case.Accepted) 'incorrect fixture acceptance'
  }
}

Run-Test 'large disks retain 64-bit filler arithmetic without touching a disk' {
  $chaos = Read-Script (Join-Path $SourceRoot 'chaos.ps1')
  $assignment = $chaos.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$fill' }, $true)
  Assert-That ($null -ne $assignment) 'filler arithmetic missing'
  $free = [long]8GB
  . ([scriptblock]::Create($assignment.Extent.Text))
  Assert-That ($fill -eq ([long]8GB - 150MB)) 'filler arithmetic overflowed'
}
Run-Test 'timing rows become a Markdown table in the job summary' {
  . ([scriptblock]::Create((Get-Definition 'Write-SummaryTable')))
  $saved = $env:GITHUB_STEP_SUMMARY
  $env:GITHUB_STEP_SUMMARY = [IO.Path]::GetTempFileName()
  try {
    Write-SummaryTable 'Recovery' @([pscustomobject][ordered]@{ event = 'Core killed'; recoverS = 3.2; proxy = 'a|b' })
    $text = Get-Content $env:GITHUB_STEP_SUMMARY -Raw
    Assert-That ($text -match '\| event \| recoverS \| proxy \|') 'header row missing'
    Assert-That ($text -match '\| Core killed \| 3\.2 \| a/b \|') 'data row missing or a pipe not escaped'
  } finally {
    Remove-Item $env:GITHUB_STEP_SUMMARY -ErrorAction SilentlyContinue
    $env:GITHUB_STEP_SUMMARY = $saved
  }
}
Run-Test 'filtered DNS capture counts packets, never filter or interface metadata' {
  . ([scriptblock]::Create((Get-Definition 'Get-DnsPacketCount')))
  $header = @(0x0a0d0d0a, 28, 0x1a2b3c4d, 1, -1, -1, 28, 1, 20, 1, 65535, 20)
  $stats = @(5, 24, 0, 0, 0, 24)
  $packet = @(6, 36, 0, 0, 0, 4, 4, 0, 36)
  function Measure-Fixture([int[]]$Words) {
    $memory = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($memory)
    try {
      foreach ($word in $Words) { $writer.Write($word) }
      $memory.Position = 0
      Get-DnsPacketCount $memory
    } finally { $writer.Dispose() }
  }
  Assert-That ((Measure-Fixture ($header + $stats)) -eq 0) 'metadata counted as a packet'
  Assert-That ((Measure-Fixture ($header + $packet + $stats)) -eq 1) 'a single packet was overlooked'
  Assert-That ((Measure-Fixture ($header + $packet + $packet + $stats)) -eq 2) 'packet count is wrong'
  foreach ($bad in @(@(), @(1, 20, 1, 65535, 20), $header[0..6], ($header + @(6, 0, 0)), ($header + @(6, 36, 36)), ($header + @(5, 24, 0, 0, 0, 28)))) {
    $accepted = $true
    try { Measure-Fixture $bad | Out-Null } catch { $accepted = $false }
    Assert-That (-not $accepted) 'invalid capture accepted as a clean result'
  }
}
Run-Test 'packet monitor failures stop DNS verification' {
  . ([scriptblock]::Create((Get-Definition 'Invoke-PacketMonitor')))
  function pktmon { $script:LASTEXITCODE = 1 }
  $accepted = $true
  try { Invoke-PacketMonitor @('etl2pcap', 'unused.etl') } catch { $accepted = $false }
  Assert-That (-not $accepted) 'the converter failed but the script kept going'
}
Run-Test 'all harness files parse' {
  foreach ($file in Get-ChildItem $SourceRoot -Filter '*.ps1') {
    Read-Script $file.FullName | Out-Null
  }
}

"$passed passed, $($testFailures.Count) failed"
if ($testFailures.Count) { exit 1 }
