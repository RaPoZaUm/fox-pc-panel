# Sets up the PC panel to start at sign-in. Asks for admin rights once.
#   PC Panel Helper  Windows' system account, runs from C:\Program Files\PC Panel, no window
#   PC Panel         normal rights, runs server.js from this folder, no window
# Run again after changing anything in the admin folder.
param([string]$User = "$env:USERDOMAIN\$env:USERNAME", [string]$Packages = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages", [string]$Log)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  $q = { param($s) '"' + ($s -replace '(\\+)$', '$1$1') + '"' } # a \ right before the closing quote has to be doubled
  $a = "-NoProfile -ExecutionPolicy Bypass -File $(& $q $PSCommandPath) -User $(& $q $User) -Packages $(& $q $Packages)"
  if ($Log) { $a += " -Log $(& $q $Log)" }
  Start-Process (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe') -ArgumentList $a -Verb RunAs -WindowStyle Hidden -Wait
  return
}
if ($Log) { Start-Transcript $Log | Out-Null }
try {
  # Asked from Windows, not read from $env:, which any program running as you can change.
  $programs = [Environment]::GetFolderPath('ProgramFiles')
  $dest = Join-Path $programs 'PC Panel'
  $node = Join-Path $programs 'nodejs\node.exe'
  $lhm = (Get-ChildItem $Packages -Directory -Filter 'LibreHardwareMonitor.LibreHardwareMonitor*')[0].FullName
  $pm = Join-Path (Get-ChildItem $Packages -Directory -Filter 'Intel.PresentMon.Console*')[0].FullName 'presentmon.exe'
  if (-not (Test-Path $node)) { throw "Node.js not found at $node" }

  # Copy to a folder only admins can change, and check the copy there: the originals could be swapped after a check.
  $new = Join-Path $dest 'new'
  if (Test-Path $new) { Remove-Item $new -Recurse -Force }
  New-Item -ItemType Directory "$new\lib" -Force | Out-Null
  Copy-Item "$PSScriptRoot\admin\helper.js", "$PSScriptRoot\admin\sensors.ps1", $pm $new
  Copy-Item "$lhm\*.dll" "$new\lib"
  $sig = Get-AuthenticodeSignature "$new\presentmon.exe"
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Intel Corporation') { throw 'PresentMon is not signed by Intel' }

  # Stop the previous version, if any, and keep the 2-minute check from starting it again meanwhile.
  # Only the panel uses ports 8770 and 8771.
  'PC Panel', 'PC Panel Helper' | ForEach-Object { Disable-ScheduledTask $_ -ErrorAction SilentlyContinue | Out-Null }
  Stop-ScheduledTask 'PC Panel' -ErrorAction SilentlyContinue
  Stop-ScheduledTask 'PC Panel Helper' -ErrorAction SilentlyContinue
  Get-NetTCPConnection -LocalPort 8770, 8771 -State Listen -ErrorAction SilentlyContinue |
    ForEach-Object { Get-Process -Id $_.OwningProcess } | Where-Object Name -eq 'node' | Stop-Process -Force
  Start-Sleep 2

  if (Test-Path "$dest\lib") { Remove-Item "$dest\lib" -Recurse -Force } # no leftovers from older versions
  Move-Item "$new\*" $dest -Force

  $settings = @{ ExecutionTimeLimit = [TimeSpan]::Zero; AllowStartIfOnBatteries = $true; DontStopIfGoingOnBatteries = $true
                 MultipleInstances = 'IgnoreNew'; RestartCount = 3; RestartInterval = [TimeSpan]::FromMinutes(1) }
  # At sign-in, and again every 2 minutes in case something closed it (a Node.js update does).
  # IgnoreNew above makes the repeat do nothing while the program is still running.
  $trigger = @(
    New-ScheduledTaskTrigger -AtLogOn -User $User
    New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 2)
  )
  # The helper runs as the system account (S-1-5-18), not as you with admin rights: it would then take your
  # environment variables, and through one like NODE_OPTIONS any program could run its own code as admin.
  Register-ScheduledTask 'PC Panel Helper' -Force -Trigger $trigger -Settings (New-ScheduledTaskSettingsSet @settings) `
    -Description 'CPU sensors and frame rates for the phone panel (admin part)' `
    -Principal (New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest) `
    -Action (New-ScheduledTaskAction -Execute $node -Argument "`"$dest\helper.js`"" -WorkingDirectory $dest) | Out-Null
  Register-ScheduledTask 'PC Panel' -Force -Trigger $trigger -Settings (New-ScheduledTaskSettingsSet @settings) `
    -Description 'Stats panel shown on the phone over USB' `
    -Principal (New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited) `
    -Action (New-ScheduledTaskAction -Execute (Join-Path ([Environment]::SystemDirectory) 'conhost.exe') -Argument "--headless `"$node`" `"$PSScriptRoot\server.js`"" -WorkingDirectory $PSScriptRoot) | Out-Null
  Start-ScheduledTask 'PC Panel Helper'
  Start-ScheduledTask 'PC Panel'
  'Installed'
} catch {
  "FAILED: $_"
  'PC Panel', 'PC Panel Helper' | ForEach-Object { Enable-ScheduledTask $_ -ErrorAction SilentlyContinue | Out-Null }
} finally {
  if ($new -and (Test-Path $new)) { Remove-Item $new -Recurse -Force -ErrorAction SilentlyContinue }
  if ($Log) { Stop-Transcript | Out-Null }
}
