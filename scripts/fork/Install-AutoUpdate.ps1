<#
  Registers a scheduled task that keeps this Veyra folder up to date by itself:
  Update-Veyra.ps1 -Unattended -SyncRuntime, 5 minutes after logon and every 4
  hours while logged on, with no window (conhost --headless). If Veyra is open the
  update waits for the next run. Results go to logs\update.log and a Windows
  notification.

    Install-AutoUpdate.ps1             register (or re-register) the task
    Install-AutoUpdate.ps1 -Uninstall  remove it
    Install-AutoUpdate.ps1 -RunNow     register and start one run now

  Runs as the current user; no administrator rights needed.
#>
param([switch]$Uninstall, [switch]$RunNow, [int]$EveryHours = 4)
$ErrorActionPreference = 'Stop'
$app = $PSScriptRoot
$name = 'Veyra (improved UI) auto-update'

if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Removed the scheduled task '$name'."
    exit 0
}

$script = Join-Path $app 'Update-Veyra.ps1'
if (-not (Test-Path $script)) { throw "Update-Veyra.ps1 is not next to this script ($app)." }
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name

$psArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Unattended -SyncRuntime"
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$action = New-ScheduledTaskAction -Execute $conhost -Argument "--headless powershell.exe $psArgs" -WorkingDirectory $app

$logon = New-ScheduledTaskTrigger -AtLogOn -User $user
$logon.Delay = 'PT5M'
$repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddMinutes(30) -RepetitionInterval (New-TimeSpan -Hours $EveryHours)

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -RunOnlyIfNetworkAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 1)
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $name -Action $action -Trigger $logon, $repeat -Settings $settings -Principal $principal `
    -Description "Installs new releases of the improved-UI Veyra fork into $app (Update-Veyra.ps1 -Unattended -SyncRuntime). Log: $app\logs\update.log" -Force | Out-Null
Write-Host "Registered '$name': 5 minutes after logon and every $EveryHours hours. Log: $app\logs\update.log"
if ($RunNow) { Start-ScheduledTask -TaskName $name; Write-Host 'Started one run now.' }
