// The part that needs admin rights: frame timing (PresentMon) and CPU sensors.
// Installed to Program Files by install.ps1 and started by a scheduled task.
// Read-only, and reachable from this PC only:
//   GET /fps     -> [{ pid, exe, fps, low, ms }]
//   GET /sensors -> { temp, power }
const http = require('http');
const path = require('path');
const readline = require('readline');
const { spawn } = require('child_process');

const PORT = 8771;
const WINDOW_MS = 30000; // history used for the 1% low
const chains = new Map(); // "pid:swapchain" -> { pid, exe, frames: [{ at, ms }] }

// Starts a program, hands over its output line by line, and restarts it if it stops.
function keepRunning(name, exe, args, onStart, onLine) {
  onStart();
  const p = spawn(exe, args, { windowsHide: true, cwd: __dirname });
  readline.createInterface({ input: p.stdout }).on('line', onLine);
  p.stderr.on('data', (d) => console.error(`${name}: ${String(d).trim()}`));
  p.on('error', (e) => console.error(`${name}: ${e.message}`));
  p.on('close', () => setTimeout(keepRunning, 5000, name, exe, args, onStart, onLine));
}

let col = null;
keepRunning('presentmon', path.join(__dirname, 'presentmon.exe'), [
  '--output_stdout', '--no_console_stats', '--v1_metrics',
  '--no_track_display', '--no_track_gpu', '--no_track_input',
  '--session_name', 'PCPanel', '--stop_existing_session',
], () => { col = null; }, (line) => {
  const v = line.split(',');
  if (!col) {
    const find = (name) => v.findIndex((h) => h.trim().toLowerCase() === name);
    const c = { exe: find('application'), pid: find('processid'), chain: find('swapchainaddress'), ms: find('msbetweenpresents') };
    if (Object.values(c).every((i) => i >= 0)) col = { ...c, count: v.length };
    return;
  }
  // A program name with commas in it spreads over several columns: put it back together.
  if (v.length > col.count) v.splice(col.exe, v.length - col.count + 1, v.slice(col.exe, col.exe + v.length - col.count + 1).join(','));
  const ms = parseFloat(v[col.ms]);
  if (!(ms > 0)) return;
  const key = `${v[col.pid]}:${v[col.chain]}`;
  let c = chains.get(key);
  if (!c) chains.set(key, (c = { pid: Number(v[col.pid]), exe: v[col.exe], frames: [] }));
  c.frames.push({ at: Date.now(), ms });
});

let sensors = {};
let sensorsAt = 0;
keepRunning('sensors', path.join(process.env.SystemRoot, 'System32\\WindowsPowerShell\\v1.0\\powershell.exe'), [
  '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'sensors.ps1'),
], () => {}, (line) => {
  try { sensors = JSON.parse(line); sensorsAt = Date.now(); } catch {}
});
setInterval(() => {
  const cutoff = Date.now() - WINDOW_MS;
  for (const [key, c] of chains) {
    const keep = c.frames.findIndex((f) => f.at >= cutoff);
    if (keep < 0) chains.delete(key);
    else if (keep > 0) c.frames.splice(0, keep);
  }
}, 1000);

function summary() {
  const now = Date.now();
  const byPid = new Map();
  for (const c of chains.values()) {
    // Average over the last second or so of frames, newest first.
    let sum = 0;
    let n = 0;
    for (let i = c.frames.length - 1; i >= 0 && sum < 1000; i--) { sum += c.frames[i].ms; n++; }
    if (now - c.frames.at(-1).at > 3000) continue;
    const worst = c.frames.map((f) => f.ms).sort((a, b) => b - a).slice(0, Math.max(1, Math.round(c.frames.length / 100)));
    const row = {
      pid: c.pid,
      exe: c.exe,
      fps: (1000 * n) / sum,
      low: 1000 / (worst.reduce((a, b) => a + b, 0) / worst.length),
      ms: sum / n,
    };
    // An app can draw to several surfaces; report its busiest one.
    if (!byPid.has(c.pid) || byPid.get(c.pid).fps < row.fps) byPid.set(c.pid, row);
  }
  return [...byPid.values()];
}

// Answer only requests addressed to this PC by its own name. Otherwise a website could point
// its own name at 127.0.0.1 and read this from the browser (DNS rebinding).
const HOSTS = [`localhost:${PORT}`, `127.0.0.1:${PORT}`];
http.createServer((req, res) => {
  if (!HOSTS.includes(req.headers.host)) return res.writeHead(403).end();
  const reply = {
    '/fps': summary,
    '/sensors': () => (Date.now() - sensorsAt < 5000 ? sensors : {}),
  }[req.url];
  if (req.method !== 'GET' || !reply) return res.writeHead(404).end();
  res.writeHead(200, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(reply()));
}).on('error', (e) => { console.error(e.message); process.exit(1); }).listen(PORT, '127.0.0.1');