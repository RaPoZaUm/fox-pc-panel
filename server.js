// PC stats panel: serves index.html and streams live stats once a second.
// Usage: node server.js   (no dependencies)
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const readline = require('readline');
const { spawn, execFile } = require('child_process');

const PORT = 8770;
// settings.json is optional and stays on this PC: { "serial": "..." } picks the phone when several are connected.
let settings = {};
try { settings = JSON.parse(fs.readFileSync(path.join(__dirname, 'settings.json'), 'utf8')); } catch (e) { if (e.code !== 'ENOENT') console.error('settings.json:', e.message); }
const PHONE = process.env.PANEL_SERIAL || settings.serial;
const GPU_FIELDS = ['temperature.gpu', 'utilization.gpu', 'memory.used', 'memory.total', 'power.draw', 'power.limit'];

// --- GPU: one long-running nvidia-smi, restarted if it exits
let gpu = null;
let gpuAt = 0;
let smi = null;
function startGpu() {
  smi = spawn('nvidia-smi', [`--query-gpu=${GPU_FIELDS}`, '--format=csv,noheader,nounits', '--loop=1'], { windowsHide: true });
  readline.createInterface({ input: smi.stdout }).on('line', (line) => {
    const v = line.split(',').map((s) => (Number.isFinite(parseFloat(s)) ? parseFloat(s) : null));
    if (v.length !== GPU_FIELDS.length) return;
    const [temp, load, memUsed, memTotal, power, powerLimit] = v;
    gpu = { temp, load, memUsed, memTotal, power, powerLimit };
    gpuAt = Date.now();
  });
  smi.on('error', (e) => console.error('nvidia-smi:', e.message));
  smi.on('close', () => setTimeout(startGpu, 5000));
}

// --- CPU: load per thread from the change in tick counts
let lastCpu = os.cpus();
function cpuLoad() {
  const now = os.cpus();
  let busyAll = 0;
  let totalAll = 0;
  const threads = now.map((c, i) => {
    const sum = (t) => t.user + t.nice + t.sys + t.idle + t.irq;
    const total = sum(c.times) - sum(lastCpu[i].times);
    const busy = total - (c.times.idle - lastCpu[i].times.idle);
    busyAll += busy;
    totalAll += total;
    return total > 0 ? Math.round((100 * busy) / total) : 0;
  });
  lastCpu = now;
  return { load: totalAll > 0 ? Math.round((100 * busyAll) / totalAll) : 0, threads };
}

// --- Admin helper (admin/helper.js): CPU sensors and frame rates
// Its answers are checked, not trusted: another program could be using its port.
function fromHelper(route, done) {
  const req = http.get(`http://127.0.0.1:8771${route}`, { signal: AbortSignal.timeout(3000) }, (res) => {
    let body = '';
    res.setEncoding('utf8');
    res.on('data', (d) => { body += d; if (body.length > 1e6) res.destroy(); });
    res.on('error', () => done(null));
    res.on('end', () => {
      let data = null;
      try { data = JSON.parse(body); } catch {}
      done(data);
    });
  });
  req.on('error', () => done(null));
}

let sensors = {};
const readSensors = () => fromHelper('/sensors', (s) => {
  sensors = {};
  for (const k of ['temp', 'power']) if (Number.isFinite(s?.[k])) sensors[k] = s[k];
});

// --- Game: the full-screen app in front, matched to its frame rate
let front = null;
let frontProc = null;
function startFront() {
  frontProc = spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'foreground.ps1')], { windowsHide: true });
  readline.createInterface({ input: frontProc.stdout }).on('line', (line) => {
    let now;
    try { now = JSON.parse(line); } catch { return; }
    if ('pid' in now) front = now;
    setAway(now.away, now.sleep);
  });
  frontProc.on('error', (e) => console.error('foreground:', e.message));
  frontProc.on('close', () => { front = null; setTimeout(startFront, 5000); });
}

// The fox wears a headset or watches a small screen, depending on where Windows plays sound.
// Windows calls most headsets plain speakers, so they are told apart by name.
const HEADSETS = ['headset', 'headphone', 'earphone', 'earbuds', 'airpods', 'fones', ...(settings.headsets || [])].map((s) => s.toLowerCase());
const soundTo = (name) => !name ? null : HEADSETS.some((h) => name.toLowerCase().includes(h)) ? 'headset' : 'speakers';

let games = { names: {}, ignore: [] };
function loadGames() {
  try { games = { ...games, ...JSON.parse(fs.readFileSync(path.join(__dirname, 'games.json'), 'utf8')) }; } catch (e) { console.error('games.json:', e.message); }
}

let current = null; // the game being shown; kept while it draws, even if you click another window
let game = null;
const readGame = () => fromHelper('/fps', (list) => {
  const valid = (Array.isArray(list) ? list : []).filter((r) => r && [r.pid, r.fps, r.low, r.ms].every(Number.isFinite));
  const rows = new Map(valid.map((r) => [r.pid, r]));
  const exe = (front?.exe || '').toLowerCase();
  const named = Object.hasOwn(games.names, exe) && games.names[exe];
  if (front && rows.has(front.pid) && !games.ignore.includes(exe) && (front.full || named)) {
    current = { pid: front.pid, name: named || front.title.trim() || front.exe };
  }
  const row = current && rows.get(current.pid);
  if (!row) current = null;
  game = row ? { name: current.name, fps: row.fps, low: row.low, ms: row.ms } : null;
  if (row) track(row);
});

// --- After a game closes: how long, how fast, how hot. Shown for a minute.
const MIN_PLAYED = 60000;
const sessions = new Map(); // pid -> totals so far
let summary = null;
function track(row) {
  const now = Date.now();
  const s = sessions.get(row.pid) || { played: 0, at: now, fps: 0, n: 0, cpu: null, gpu: null };
  s.name = current.name;
  s.played += Math.min(now - s.at, 60000); // loading screens count, a night asleep does not
  s.at = now;
  s.fps += row.fps;
  s.n++;
  if (sensors.temp) s.cpu = Math.max(s.cpu, sensors.temp);
  if (gpu?.temp) s.gpu = Math.max(s.gpu, gpu.temp);
  sessions.set(row.pid, s);
}
function endSessions() {
  for (const [pid, s] of sessions) {
    try { process.kill(pid, 0); continue; } catch (e) { if (e.code === 'EPERM') continue; } // signal 0 only asks: is it running?
    sessions.delete(pid);
    if (s.played >= MIN_PLAYED) summary = { name: s.name, minutes: Math.round(s.played / 60000), fps: s.fps / s.n, cpu: s.cpu, gpu: s.gpu, until: Date.now() + 60000 };
  }
  if (summary && Date.now() > summary.until) summary = null;
}

// --- Weather, if settings.json says where: { "weather": { "lat": 0.0, "lon": 0.0 } }
let weather = null;
async function readWeather() {
  const { lat, lon } = settings.weather || {};
  if (!Number.isFinite(lat) || !Number.isFinite(lon)) return;
  let next = 60000;
  try {
    // One decimal is about 10 km: enough for weather, and says no more than the town.
    const r = await fetch(`https://api.open-meteo.com/v1/forecast?latitude=${lat.toFixed(1)}&longitude=${lon.toFixed(1)}&current=temperature_2m,weather_code,is_day`, { signal: AbortSignal.timeout(10000) });
    const c = (await r.json()).current;
    weather = { temp: c.temperature_2m, code: c.weather_code, day: !!c.is_day, at: Date.now() };
    next = 15 * 60000;
  } catch (e) { console.error('weather:', e.message); }
  setTimeout(readWeather, next);
}

// --- Phone: keep the USB tunnel alive, and open the panel when the phone appears
const adb = (args, timeout, done) => execFile('adb', [...(PHONE ? ['-s', PHONE] : []), ...args], { windowsHide: true, timeout }, done);
const clients = new Set();

// --- Temperature history: 5 minutes, one point per 5 seconds. Averaging hides the CPU's constant little jumps.
const history = { cpu: [], gpu: [] };
const bucket = { cpu: [], gpu: [] };
let seconds = 0;
function remember(temps) {
  const full = ++seconds % 5 === 0;
  for (const k of ['cpu', 'gpu']) {
    if (Number.isFinite(temps[k])) bucket[k].push(temps[k]);
    if (!full) continue;
    const b = bucket[k];
    history[k].push(b.length ? Math.round((10 * b.reduce((x, y) => x + y, 0)) / b.length) / 10 : null);
    if (history[k].length > 60) history[k].shift();
    bucket[k] = [];
  }
}

let linked = null;
let opening = null;
let linking = false;
// The first adb command after a restart also starts adb's background server, which can take several
// seconds. Stopping the command too early stops that server too, so every retry would fail the same way.
function linkPhone() {
  if (linking) return;
  linking = true;
  adb(['reverse', `tcp:${PORT}`, `tcp:${PORT}`], 30000, (err) => {
    linking = false;
    if (linked === !err) return;
    linked = !err;
    console.log(linked ? 'Phone linked over USB' : 'Phone not connected, retrying...');
    clearTimeout(opening);
    // A panel that is still open reconnects by itself, so give it time first.
    if (linked && away) adb(['shell', 'input keyevent KEYCODE_SLEEP'], 5000, () => {});
    else if (linked) opening = setTimeout(openPanel, 10000);
  });
}
// The phone's screen follows the PC: off when it is locked or going to sleep, on when you are back.
let away = false;
let goodnight = null;
function screenOff() {
  clearTimeout(goodnight);
  goodnight = null;
  adb(['shell', 'input keyevent KEYCODE_SLEEP'], 5000, () => {});
}
function setAway(now, sleeping) {
  if (now === away) { if (sleeping && goodnight) screenOff(); return; }
  away = now;
  console.log(away ? 'PC locked or going to sleep: phone screen off' : 'PC in use again: phone screen on');
  clearTimeout(opening);
  send(); // the foxes say goodnight first, except when Windows is about to sleep and there is no time
  if (away) { if (sleeping) screenOff(); else goodnight = setTimeout(screenOff, 2800); return; }
  clearTimeout(goodnight);
  goodnight = null;
  adb(['shell', 'input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard'], 5000, () => {});
  // The panel normally reappears by itself; this opens it if it did not.
  opening = setTimeout(() => { fillScreen(); opening = setTimeout(openPanel, 7000); }, 3000);
}
// Locking the phone ends full screen, and landscape with it. Only a tap brings them back,
// sent only if the panel is what the phone is showing (a hidden panel is not connected).
const TAP = 'dumpsys window | grep mCurrentFocus | grep -q com.android.chrome && input tap 540 1000';
function fillScreen() {
  if ([...clients].some((c) => c.onPhone)) adb(['shell', TAP], 5000, () => {});
}
function openPanel() {
  if (away || [...clients].some((c) => c.onPhone)) return;
  console.log('Opening the panel on the phone');
  // The tap makes it full screen, and is only sent if Chrome really is in front.
  adb(['shell', [
    'input keyevent KEYCODE_WAKEUP', 'wm dismiss-keyguard', 'sleep 1',
    `am start -a android.intent.action.VIEW -d http://localhost:${PORT}/ --es com.android.browser.application_id pcpanel com.android.chrome`,
    'sleep 5',
    TAP,
  ].join('; ')], 20000, () => {});
}

let stats = null;
function send() {
  if (!stats) return;
  const line = `data: ${JSON.stringify({ ...stats, away })}\n\n`;
  for (const c of clients) {
    if (c.writableLength > 1e6) c.destroy(); // connected, but not reading
    else c.write(line);
  }
}

// Answer only requests addressed to this PC by its own name. Otherwise a website could point
// its own name at 127.0.0.1 and read this from the browser (DNS rebinding).
const HOSTS = [`localhost:${PORT}`, `127.0.0.1:${PORT}`];
// Other sites cannot connect either: their page would be taken for the phone's. They may only link to the panel.
function welcome({ url, headers: h }) {
  if (!HOSTS.includes(h.host) || (h.origin && !HOSTS.some((host) => h.origin === `http://${host}`))) return false;
  return !['cross-site', 'same-site'].includes(h['sec-fetch-site']) || (url === '/' && h['sec-fetch-mode'] === 'navigate');
}
const MAX_CLIENTS = 10;
const server = http.createServer((req, res) => {
  if (!welcome(req)) return res.writeHead(403).end();
  if (req.url === '/events') {
    res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' });
    res.write('retry: 2000\n\n');
    res.onPhone = /Android/.test(req.headers['user-agent'] || '');
    if (clients.size >= MAX_CLIENTS) [...clients][0].destroy(); // the oldest makes room
    clients.add(res);
    req.on('close', () => clients.delete(res));
  } else if (req.url === '/') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Security-Policy': "frame-ancestors 'none'" });
    fs.createReadStream(path.join(__dirname, 'index.html')).pipe(res);
  } else {
    res.writeHead(404).end();
  }
});

server.on('error', (e) => {
  console.error(e.message);
  process.exit(1);
});

// Loopback only: reachable from this PC and, through adb, the phone.
server.listen(PORT, '127.0.0.1', () => {
  console.log(`Panel at http://localhost:${PORT}`);
  startGpu();
  linkPhone();
  setInterval(linkPhone, 5000);
  setInterval(readSensors, 1000);
  loadGames();
  fs.watchFile(path.join(__dirname, 'games.json'), loadGames);
  startFront();
  setInterval(readGame, 1000);
  setInterval(endSessions, 2000);
  readWeather();
  setInterval(() => {
    stats = {
      cpu: { ...cpuLoad(), ...sensors },
      gpu: Date.now() - gpuAt < 5000 ? gpu : null,
      game,
      summary,
      weather: weather && Date.now() - weather.at < 2 * 3600000 ? weather : null,
      net: front && { down: front.down, up: front.up },
      sound: soundTo(front?.sound),
      ram: { used: os.totalmem() - os.freemem(), total: os.totalmem() },
    };
    remember({ cpu: stats.cpu.temp, gpu: stats.gpu?.temp });
    stats.history = history;
    send();
  }, 1000);
});

process.on('exit', () => { smi?.kill(); frontProc?.kill(); });
process.on('SIGINT', () => process.exit());
process.on('SIGTERM', () => process.exit());
