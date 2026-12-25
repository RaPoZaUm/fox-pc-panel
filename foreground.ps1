# Prints the window in front, once a second, as one JSON line:
# { pid, exe, title, full, away, down, up, sound }   full = borderless and covering its whole monitor
# down, up = network traffic in bytes per second
# sound = name of the default sound output, or null
# away = the PC is locked, or going to sleep. Sleep also sends { away: true, sleep: true } at once.
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IDevices { void EnumAudioEndpoints(); [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IDevice device); }
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IDevice { void Activate(); [PreserveSig] int OpenPropertyStore(int access, out IProps props); }
[ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IProps { void GetCount(); void GetAt(); [PreserveSig] int GetValue(ref PROPKEY key, out PROPVAR value); }
[StructLayout(LayoutKind.Sequential)] struct PROPKEY { public Guid Id; public int Pid; }
[StructLayout(LayoutKind.Sequential)] struct PROPVAR { public short Type; public short A, B, C; public IntPtr Text; public IntPtr D; }
public static class Fg {
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVAR v);
  static IDevices devices;
  public static string Sound() {
    IDevice device = null; IProps props = null;
    try {
      if (devices == null) devices = (IDevices)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")));
      if (devices.GetDefaultAudioEndpoint(0, 0, out device) != 0 || device.OpenPropertyStore(0, out props) != 0) return null;
      var name = new PROPKEY { Id = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"), Pid = 14 };
      PROPVAR v;
      if (props.GetValue(ref name, out v) != 0) return null;
      try { return v.Type == 31 ? Marshal.PtrToStringUni(v.Text) : null; } finally { PropVariantClear(ref v); }
    } catch (Exception) { devices = null; return null; }
    finally { if (props != null) Marshal.ReleaseComObject(props); if (device != null) Marshal.ReleaseComObject(device); }
  }

  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int Size; public RECT Monitor; public RECT Work; public uint Flags; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern int GetWindowLongW(IntPtr h, int i);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
  [DllImport("user32.dll")] static extern bool GetMonitorInfoW(IntPtr m, ref MONITORINFO i);
  public static string Title(IntPtr h) { var s = new StringBuilder(256); GetWindowTextW(h, s, 256); return s.ToString(); }
  public static bool Full(IntPtr h) {
    const int WS_CAPTION = 0x00C00000;
    if ((GetWindowLongW(h, -16) & WS_CAPTION) == WS_CAPTION) return false;
    RECT r; var m = new MONITORINFO(); m.Size = Marshal.SizeOf(m);
    if (!GetWindowRect(h, out r) || !GetMonitorInfoW(MonitorFromWindow(h, 2), ref m)) return false;
    return r.L <= m.Monitor.L && r.T <= m.Monitor.T && r.R >= m.Monitor.R && r.B >= m.Monitor.B;
  }

  [DllImport("wtsapi32.dll")] static extern bool WTSQuerySessionInformationW(IntPtr server, int session, int what, out IntPtr data, out int size);
  [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);
  public static bool Locked() {
    IntPtr p; int size;
    if (!WTSQuerySessionInformationW(IntPtr.Zero, -1, 25, out p, out size)) return false; // 25 = WTSSessionInfoEx
    try { return Marshal.ReadInt32(p, 0) == 1 && Marshal.ReadInt32(p, 16) == 0; } // SessionFlags: 0 = locked, 1 = unlocked
    finally { WTSFreeMemory(p); }
  }

  delegate uint PowerCallback(IntPtr context, uint type, IntPtr setting);
  [StructLayout(LayoutKind.Sequential)] struct SUBSCRIBE { public PowerCallback Callback; public IntPtr Context; }
  [StructLayout(LayoutKind.Sequential)] struct LASTINPUT { public int Size; public uint Time; }
  [DllImport("powrprof.dll")] static extern uint PowerRegisterSuspendResumeNotification(uint flags, ref SUBSCRIBE s, out IntPtr handle);
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUT i);
  static SUBSCRIBE sub; // static, so the callback is never garbage collected
  static volatile bool asleep;
  static volatile int sleptAt;
  public static uint WatchSleep() {
    IntPtr handle;
    sub.Callback = (context, type, setting) => {
      if (type == 4) { // about to sleep: hold Windows back briefly so the phone gets the message
        sleptAt = Environment.TickCount; asleep = true;
        Console.WriteLine("{\"away\":true,\"sleep\":true}");
        System.Threading.Thread.Sleep(1500);
      } else if (type == 7) asleep = false; // woken by a person, not by a background task
      return 0;
    };
    return PowerRegisterSuspendResumeNotification(2, ref sub, out handle);
  }
  // Traffic of the busiest adapter that leads to the internet. Not a sum: a VPN would count everything twice.
  static readonly System.Collections.Generic.Dictionary<string, long[]> seen = new System.Collections.Generic.Dictionary<string, long[]>();
  static readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
  static double sampledAt;
  public static long[] Net() {
    var best = new long[2];
    double now = clock.Elapsed.TotalSeconds, secs = now - sampledAt;
    sampledAt = now;
    try {
      foreach (var n in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces()) {
        if (n.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up || n.GetIPProperties().GatewayAddresses.Count == 0) continue;
        var s = n.GetIPStatistics();
        long[] old;
        if (seen.TryGetValue(n.Id, out old)) {
          long down = (long)((s.BytesReceived - old[0]) / secs), up = (long)((s.BytesSent - old[1]) / secs);
          if (down >= 0 && up >= 0 && down + up > best[0] + best[1]) best = new[] { down, up };
        }
        seen[n.Id] = new[] { s.BytesReceived, s.BytesSent };
      }
    } catch (System.Net.NetworkInformation.NetworkInformationException) { }
    return best;
  }
  public static bool Away() {
    if (asleep) { // in case the wake message never comes, input well after going to sleep counts too
      var i = new LASTINPUT(); i.Size = Marshal.SizeOf(i);
      if (GetLastInputInfo(ref i) && unchecked((int)i.Time - sleptAt) > 5000) asleep = false;
    }
    return asleep || Locked();
  }
}
'@
[void][Fg]::SetProcessDPIAware()
[void][Fg]::WatchSleep()
while ($true) {
  $h = [Fg]::GetForegroundWindow()
  $id = [uint32]0
  [void][Fg]::GetWindowThreadProcessId($h, [ref]$id)
  $exe = (Get-Process -Id $id -ErrorAction SilentlyContinue).ProcessName
  $net = [Fg]::Net()
  [Console]::WriteLine((@{ pid = $id; exe = $exe; title = [Fg]::Title($h); full = [Fg]::Full($h); away = [Fg]::Away(); down = $net[0]; up = $net[1]; sound = [Fg]::Sound() } | ConvertTo-Json -Compress))
  Start-Sleep -Seconds 1
}
