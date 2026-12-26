# Removes both startup tasks and C:\Program Files\PC Panel. Asks for admin rights.
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  Start-Process (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe') -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs -Wait
  return
}
foreach ($task in 'PC Panel', 'PC Panel Helper') {
  Stop-ScheduledTask $task -ErrorAction SilentlyContinue
  Unregister-ScheduledTask $task -Confirm:$false -ErrorAction SilentlyContinue
}
foreach ($port in 8770, 8771) {
  Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
    ForEach-Object { Get-Process -Id $_.OwningProcess } | Where-Object Name -eq 'node' | Stop-Process -Force
}
Start-Sleep 2
Remove-Item (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PC Panel') -Recurse -Force -ErrorAction SilentlyContinue
