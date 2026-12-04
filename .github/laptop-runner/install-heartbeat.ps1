# Registers heartbeat.ps1 to run every 2 minutes as the current user, without a console window.
# Run once as the owner (not elevated is fine):
#   powershell -ExecutionPolicy Bypass -File install-heartbeat.ps1 [-Target C:\actions-runner\heartbeat.ps1]
# Remove with: Unregister-ScheduledTask -TaskName vps2vpn-runner-heartbeat -Confirm:$false
param([string]$Target = 'C:\actions-runner\heartbeat.ps1')
$ErrorActionPreference = 'Stop'

Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'heartbeat.ps1') -Destination $Target -Force
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
# conhost --headless keeps the 2-minute run from flashing a window
$action = New-ScheduledTaskAction -Execute 'conhost.exe' `
    -Argument "--headless `"$ps`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Target`""
$every = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
$logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$logon.Repetition = $every.Repetition
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopIfGoingOnBatteries -AllowStartIfOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'vps2vpn-runner-heartbeat' -Action $action -Trigger $every, $logon -Settings $settings `
    -Description 'Tells GitHub (repository variable LAPTOP_SEEN) whether the laptop CI runner can take jobs' -Force | Out-Null
& $ps -NoProfile -ExecutionPolicy Bypass -File $Target
"heartbeat installed; LAPTOP_SEEN = " + (gh variable get LAPTOP_SEEN --repo xydadada/vps2vpn-client)
