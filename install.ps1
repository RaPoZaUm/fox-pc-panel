# Sets up the PC panel to start at sign-in. Asks for admin rights once.
#   PC Panel Helper  admin rights, runs from C:\Program Files\PC Panel, no window
#   PC Panel         normal rights, runs server.js from this folder, no window
# Run again after changing anything in the admin folder.
param([string]$User = "$env:USERDOMAIN\$env:USERNAME", [string]$Packages = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages", [string]$Log)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  $a = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -User `"$User`" -Packages `"$Packages`""
  if ($Log) { $a += " -Log `"$Log`"" }
  Start-Process powershell.exe -ArgumentList $a -Verb RunAs -WindowStyle Hidden -Wait
  return
}
if ($Log) { Start-Transcript $Log | Out-Null }
try {
  $dest = Join-Path $env:ProgramFiles 'PC Panel'
  $node = Join-Path $env:ProgramFiles 'nodejs\node.exe'
  $lhm = (Get-ChildItem $Packages -Directory -Filter 'LibreHardwareMonitor.LibreHardwareMonitor*')[0].FullName
  $pm = Join-Path (Get-ChildItem $Packages -Directory -Filter 'Intel.PresentMon.Console*')[0].FullName 'presentmon.exe'
  if (-not (Test-Path $node)) { throw "Node.js not found at $node" }
  $sig = Get-AuthenticodeSignature $pm
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Intel Corporation') { throw 'PresentMon is not signed by Intel' }

  # Stop the previous version, if any. Only the panel uses ports 8770 and 8771.
  Stop-ScheduledTask 'PC Panel' -ErrorAction SilentlyContinue
  Stop-ScheduledTask 'PC Panel Helper' -ErrorAction SilentlyContinue
  Get-NetTCPConnection -LocalPort 8770, 8771 -State Listen -ErrorAction SilentlyContinue |
    ForEach-Object { Get-Process -Id $_.OwningProcess } | Where-Object Name -eq 'node' | Stop-Process -Force
  Start-Sleep 2

  New-Item -ItemType Directory "$dest\lib" -Force | Out-Null
  Copy-Item "$PSScriptRoot\admin\helper.js", "$PSScriptRoot\admin\sensors.ps1", $pm $dest -Force
  Copy-Item "$lhm\*.dll" "$dest\lib" -Force

  $settings = @{ ExecutionTimeLimit = [TimeSpan]::Zero; AllowStartIfOnBatteries = $true; DontStopIfGoingOnBatteries = $true
                 MultipleInstances = 'IgnoreNew'; RestartCount = 3; RestartInterval = [TimeSpan]::FromMinutes(1) }
  # At sign-in, and again every 2 minutes in case something closed it (a Node.js update does).
  # IgnoreNew above makes the repeat do nothing while the program is still running.
  $trigger = @(
    New-ScheduledTaskTrigger -AtLogOn -User $User
    New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 2)
  )
  Register-ScheduledTask 'PC Panel Helper' -Force -Trigger $trigger -Settings (New-ScheduledTaskSettingsSet @settings) `
    -Description 'CPU sensors and frame rates for the phone panel (admin part)' `
    -Principal (New-ScheduledTaskPrincipal -UserId $User -LogonType S4U -RunLevel Highest) `
    -Action (New-ScheduledTaskAction -Execute $node -Argument "`"$dest\helper.js`"" -WorkingDirectory $dest) | Out-Null
  Register-ScheduledTask 'PC Panel' -Force -Trigger $trigger -Settings (New-ScheduledTaskSettingsSet @settings) `
    -Description 'Stats panel shown on the phone over USB' `
    -Principal (New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited) `
    -Action (New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument "--headless `"$node`" `"$PSScriptRoot\server.js`"" -WorkingDirectory $PSScriptRoot) | Out-Null
  Start-ScheduledTask 'PC Panel Helper'
  Start-ScheduledTask 'PC Panel'
  'Installed'
} catch { "FAILED: $_" } finally { if ($Log) { Stop-Transcript | Out-Null } }
