# Fox PC Panel

![The panel during a game: CPU numbers on the left, GPU numbers on the right, and a fox with a Santa hat and a headset in between](docs/headset.png)

![The same panel when sound goes to speakers: the fox watches a small screen](docs/monitor.png)

*Sample numbers.*

An old Android phone, plugged into the PC over USB, that shows live PC stats: CPU and GPU load, temperatures with a 5-minute graph, RAM, VRAM, power, and the frame rate of the game you are playing. The screen is themed around plush foxes: one big fox sits between the CPU and GPU numbers. It falls asleep when both are idle, looks at whichever is busier, and sweats and leans away when one runs hot.

It also shows network speed, optional weather, and a one-minute summary after each game (time played, average FPS, peak CPU and GPU temperature). The fox blinks, twitches its ears, wears a headset in games when the sound goes to one (or watches a small screen when it goes to speakers), winces at stutters, says goodnight when the PC locks and waves when you are back. Tap it to pet it. A different fox takes a turn each day, with a pumpkin fox for all of October. There are hats for Christmas, snow in winter and swim rings in summer, and the panel dims from 20:00 to 7:00.

**Only one setup has been used:** Windows 11, an NVIDIA GPU, an AMD CPU (the CPU sensor names in `admin/sensors.ps1` are AMD ones), and a Moto G6 Plus running Android 9. Other hardware may need changes.

## What you need

- Windows 11 and an Android phone with USB debugging turned on
- [Node.js](https://nodejs.org) installed in `C:\Program Files\nodejs` (no npm packages are used)
- `adb` (Android platform-tools) on your PATH
- `nvidia-smi` (comes with the NVIDIA driver) on your PATH
- Chrome on the phone
- Two tools that `install.ps1` expects to find in the WinGet packages folder (`%LOCALAPPDATA%\Microsoft\WinGet\Packages`):
  - LibreHardwareMonitor: `winget install LibreHardwareMonitor.LibreHardwareMonitor` (only its DLLs are used, for CPU temperature and power)
  - Intel PresentMon console: `winget install Intel.PresentMon.Console` (frame times; the installer refuses to continue unless it is signed by Intel)

## Setup

1. Connect the phone by USB and accept the debugging prompt.
2. Run `install.ps1` in PowerShell. It asks for admin rights once, then:
   - copies `admin/helper.js`, `admin/sensors.ps1`, PresentMon and the LibreHardwareMonitor DLLs to `C:\Program Files\PC Panel`
   - registers two tasks that start at sign-in: **PC Panel Helper** (Windows' system account, no window) and **PC Panel** (normal rights, runs `server.js` from this folder, no window)
   - starts both, and the panel opens on the phone by itself

Windows checks both tasks every 2 minutes and starts them again if something closed them, such as a Node.js update. To keep the panel off, disable both tasks in Task Scheduler.

Run `install.ps1` again after changing anything in `admin/`.

### Before you install: what runs with admin rights

The helper needs admin rights to read CPU sensors and frame times. It runs as Windows' system account rather than yours, so programs running under your account cannot influence it through environment variables. The installer checks that PresentMon is signed by Intel, but **the main LibreHardwareMonitor DLL is not signed, so it cannot be checked the same way**. It is copied from your WinGet packages folder, which any program running under your account can change, and then runs with admin rights. The same goes for this project's own folder: `install.ps1` and `admin/` are only as safe as the programs that can write there. Install LibreHardwareMonitor from WinGet yourself, and only run `install.ps1` on a PC you trust. After that, the copy in `C:\Program Files\PC Panel` can only be changed with admin rights.

## Configuration

- `settings.json` (optional, never committed): `{"serial": "<adb serial>"}` picks the phone when several are connected. Copy `settings.example.json` and put your serial in it (`adb devices` lists it). `"weather": {"lat": 0.0, "lon": 0.0}` turns the weather on; the position is rounded to one decimal (about 10 km) and sent to [Open-Meteo](https://open-meteo.com), the only online service used. Leave it out for no weather. `"headsets": ["HyperX"]` lists names, or parts of names, of sound outputs that are headsets; Windows calls most of them plain speakers. Any other output counts as speakers. Restart the **PC Panel** task's `server.js` after a change. The `PANEL_SERIAL` environment variable works too.
- `games.json`: `names` maps a program name to the name shown; `ignore` lists programs that are never treated as a game. It is reloaded when it changes.

## How it works

- `server.js` listens on `127.0.0.1:8770` only. Once a second it collects GPU stats (a long-running `nvidia-smi`), CPU load, RAM, the foreground window and the default sound output (`foreground.ps1`), and streams them to the page as Server-Sent Events.
- `index.html` is the page shown in Chrome on the phone. Its animations are short and occasional on purpose: one that never stops made the phone's processor work about five times harder. It keeps the screen awake and goes full-screen landscape on tap.
- The server drives the phone with `adb`: `adb reverse` so the phone can reach the server through USB, wake the screen, open Chrome on the panel, tap to go full screen, and turn the screen off when the PC is locked or going to sleep (and back on afterwards).
- `admin/helper.js` is the only part with admin rights. It listens on `127.0.0.1:8771` with read-only GETs (`/fps`, `/sensors`), and like `server.js` refuses requests addressed to any other site name. `server.js` also refuses connections from other websites. Programs on the PC, and probably apps on the phone, can still read the numbers shown on the panel; there is no password: frame times from PresentMon and CPU temperature/power from LibreHardwareMonitor.
- A program counts as a game when it is full-screen and in front (or listed in `games.json`), and PresentMon reports frames for it.

## Uninstall

Run `uninstall.ps1`. It asks for admin rights, removes both scheduled tasks, stops the processes on ports 8770/8771 and deletes `C:\Program Files\PC Panel`.

## Licence

[MIT](LICENSE). LibreHardwareMonitor and PresentMon are separate projects with their own licences and are not included here.
