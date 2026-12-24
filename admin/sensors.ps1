# Prints CPU temperature and power once a second as JSON, using the
# LibreHardwareMonitor library directly (no web server). Needs admin rights.
$lib = Join-Path $PSScriptRoot 'lib'
Add-Type @"
using System;
using System.IO;
using System.Reflection;
public static class LibLoader {
  // Accept whichever version of a dependency ships in the lib folder.
  public static void Use(string dir) {
    AppDomain.CurrentDomain.AssemblyResolve += (s, e) => {
      string f = Path.Combine(dir, new AssemblyName(e.Name).Name + ".dll");
      return File.Exists(f) ? Assembly.LoadFrom(f) : null;
    };
  }
}
"@
[LibLoader]::Use($lib)
[void][Reflection.Assembly]::LoadFrom((Join-Path $lib 'LibreHardwareMonitorLib.dll'))
$pc = New-Object LibreHardwareMonitor.Hardware.Computer
$pc.IsCpuEnabled = $true
$pc.Open()
$inv = [Globalization.CultureInfo]::InvariantCulture
while ($true) {
  $out = @()
  foreach ($hw in $pc.Hardware) {
    $hw.Update()
    foreach ($s in $hw.Sensors) {
      if (-not $s.Value) { continue } # missing, or 0 when it cannot be read
      $key = switch ("$($s.SensorType)/$($s.Name)") { 'Temperature/Core (Tctl/Tdie)' { 'temp' } 'Power/Package' { 'power' } }
      if ($key) { $out += '"{0}":{1}' -f $key, ([double]$s.Value).ToString('0.0', $inv) }
    }
  }
  [Console]::WriteLine('{' + ($out -join ',') + '}')
  Start-Sleep -Seconds 1
}
