// Download engine: finds/installs yt-dlp, ffmpeg and deno, runs the queue.
// Plain Node (no Electron imports) so it can be tested headless — see test/smoke.js.
'use strict';

const { spawn } = require('child_process');
const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const os = require('os');
const { EventEmitter } = require('events');
const { randomUUID } = require('crypto');

const IS_WIN = process.platform === 'win32';
const EXE = IS_WIN ? '.exe' : '';

// ---------------------------------------------------------------------------
// Tools

const WIN_SOURCES = {
  'yt-dlp': { url: 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe', label: 'yt-dlp' },
  ffmpeg: { url: 'https://github.com/yt-dlp/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip', label: 'FFmpeg', zip: ['ffmpeg.exe', 'ffprobe.exe'] },
  deno: { url: 'https://github.com/denoland/deno/releases/latest/download/deno-x86_64-pc-windows-msvc.zip', label: 'Deno (for YouTube)', zip: ['deno.exe'] },
};

class Tools {
  constructor(binDir) {
    this.binDir = binDir;
  }

  /** Our own bin folder first, then the usual system places. */
  find(name) {
    const dirs = [this.binDir];
    if (IS_WIN) dirs.push(...(process.env.PATH || '').split(';').filter(Boolean));
    else dirs.push('/opt/homebrew/bin', '/usr/local/bin', '/usr/bin');
    for (const d of dirs) {
      const p = path.join(d, name + EXE);
      try { fs.accessSync(p, fs.constants.X_OK); if (fs.statSync(p).isFile()) return p; } catch { /* next */ }
    }
    return null;
  }

  get env() {
    const sep = IS_WIN ? ';' : ':';
    const extra = IS_WIN ? [this.binDir] : [this.binDir, '/opt/homebrew/bin', '/usr/local/bin'];
    return { ...process.env, PATH: [...extra, process.env.PATH || ''].join(sep), PYTHONIOENCODING: 'utf-8', PYTHONUTF8: '1' };
  }

  /** Tools needed to run at all. deno is only needed for YouTube on Windows, but we install it there. */
  missing() {
    const need = ['yt-dlp', 'ffmpeg', 'ffprobe'];
    if (IS_WIN) need.push('deno');
    return need.filter(n => !this.find(n));
  }

  get canInstall() { return IS_WIN; }

  /** Windows: downloads whatever is missing into binDir. onProgress({label, fraction}). */
  async install(onProgress = () => {}) {
    if (!IS_WIN) throw new Error('Install yt-dlp and ffmpeg with Homebrew: brew install yt-dlp ffmpeg deno');
    await fsp.mkdir(this.binDir, { recursive: true });
    const missing = this.missing();
    const keys = Object.keys(WIN_SOURCES).filter(k =>
      missing.includes(k) || (k === 'ffmpeg' && missing.includes('ffprobe')));
    for (const key of keys) {
      const src = WIN_SOURCES[key];
      const tmp = await fsp.mkdtemp(path.join(os.tmpdir(), 'downloader-'));
      try {
        const file = path.join(tmp, path.basename(new URL(src.url).pathname));
        await downloadFile(src.url, file, f => onProgress({ label: src.label, fraction: f }));
        if (!src.zip) {
          await fsp.copyFile(file, path.join(this.binDir, path.basename(file)));
        } else {
          onProgress({ label: src.label, fraction: 1, unpacking: true });
          const code = await run(IS_WIN ? 'tar.exe' : 'tar', ['-xf', file, '-C', tmp]).code;
          if (code !== 0) throw new Error(`Could not unpack ${src.label}`);
          for (const exe of src.zip) {
            const found = await findFile(tmp, exe);
            if (!found) throw new Error(`${exe} not found in ${src.label} download`);
            await fsp.copyFile(found, path.join(this.binDir, exe));
          }
        }
      } finally {
        await fsp.rm(tmp, { recursive: true, force: true });
      }
    }
  }
}

async function downloadFile(url, dest, onProgress) {
  const res = await fetch(url, { redirect: 'follow' });
  if (!res.ok || !res.body) throw new Error(`Download failed (${res.status}) for ${url}`);
  const total = Number(res.headers.get('content-length')) || 0;
  const out = fs.createWriteStream(dest);
  let got = 0, lastReport = 0;
  const reader = res.body.getReader();
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      got += value.length;
      if (!out.write(value)) await new Promise(r => out.once('drain', r));
      if (total && Date.now() - lastReport > 150) { lastReport = Date.now(); onProgress(got / total); }
    }
  } finally {
    await new Promise((resolve, reject) => out.end(err => (err ? reject(err) : resolve())));
  }
  onProgress(1);
}

async function findFile(dir, name) {
  for (const entry of await fsp.readdir(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name);
    if (entry.isDirectory()) { const f = await findFile(p, name); if (f) return f; }
    else if (entry.name.toLowerCase() === name.toLowerCase()) return p;
  }
  return null;
}

/** Runs a process and collects its output. Returns { code, output, child }. */
function run(exe, args, { env, onLine } = {}) {
  const child = spawn(exe, args, { env: env || process.env, windowsHide: true });
  const result = { child, output: '' };
  result.code = new Promise(resolve => {
    let buf = '';
    const feed = chunk => {
      const s = chunk.toString('utf8');
      result.output += s;
      buf += s;
      const parts = buf.split(/\r\n|\r|\n/);
      buf = parts.pop();
      for (const line of parts) if (line && onLine) onLine(line);
    };
    child.stdout.on('data', feed);
    child.stderr.on('data', feed);
    child.on('error', err => { result.output += String(err); resolve(-1); });
    child.on('close', code => { if (buf && onLine) onLine(buf); resolve(code ?? -1); });
  });
  return result;
}

function killTree(child) {
  if (!child || child.exitCode !== null) return;
  if (IS_WIN) spawn('taskkill', ['/pid', String(child.pid), '/T', '/F'], { windowsHide: true });
  else child.kill('SIGTERM');
}

// ---------------------------------------------------------------------------
// Options (same meaning and file names as the Mac app)

const COMPRESSION = {
  none: { label: 'Original', tag: '', crf: [20, 22], audio: '192k' },
  high: { label: 'High', tag: 'hq', crf: [20, 22], audio: '192k' },
  balanced: { label: 'Balanced', tag: 'balanced', crf: [24, 27], audio: '128k' },
  small: { label: 'Small', tag: 'small', crf: [28, 31], audio: '96k' },
};

const resLabel = r => (r === 0 ? 'Best' : `${r}p`);
const sortedRes = s => [...s.resolutions].sort((a, b) => (b === 0) - (a === 0) || b - a);

function summary(s) {
  if (s.format === 'mp3') return 'MP3';
  const parts = ['MP4', sortedRes(s).map(resLabel).join(' ')];
  if (s.compression !== 'none') parts.push(COMPRESSION[s.compression].label + (s.hevc ? ' H.265' : ''));
  return parts.join(' · ');
}

function archiveTag(s) {
  if (s.format === 'mp3') return 'mp3';
  const res = sortedRes(s).map(r => (r === 0 ? 'best' : String(r))).join('-');
  return ['mp4', res, COMPRESSION[s.compression].tag, s.hevc ? 'hevc' : ''].filter(Boolean).join('-');
}

function isCollection(input) {
  let u;
  try { u = new URL(input); } catch { return false; }
  const host = u.hostname.toLowerCase();
  const p = u.pathname;
  const segs = p.split('/').filter(Boolean);
  if (host.includes('youtube.com')) {
    if (p.startsWith('/@') || /^\/(channel|c|user)\//.test(p) || p === '/playlist') return true;
  }
  if (host.includes('soundcloud.com') && (p.includes('/sets/') || segs.length === 1)) return true;
  if (host.includes('mixcloud.com') && segs.length === 1) return true;
  return false;
}

/** A bare YouTube channel URL lists tabs, not videos: point it at the Videos tab. */
function normalize(input) {
  let u;
  try { u = new URL(input); } catch { return input; }
  if (!u.hostname.toLowerCase().includes('youtube.com')) return input;
  const segs = u.pathname.split('/').filter(Boolean);
  const root = (segs.length === 1 && segs[0].startsWith('@')) ||
    (segs.length === 2 && ['channel', 'c', 'user'].includes(segs[0]));
  return root ? input.replace(/\/+$/, '') + '/videos' : input;
}

const safeName = s => s.replace(/[<>:"/\\|?*\x00-\x1f]/g, '-').replace(/[. ]+$/, '').trim() || 'Playlist';

// ---------------------------------------------------------------------------
// Queue

class Queue extends EventEmitter {
  constructor(tools) {
    super();
    this.tools = tools;
    this.items = [];
    this.running = false;
    this.paused = false;
    this.current = null;
    this.child = null;
  }

  changed() { this.emit('change'); }

  snapshot() {
    return {
      items: this.items.map(i => ({
        id: i.id, title: i.title, state: i.state, progress: i.progress, detail: i.detail,
        log: i.log, summary: summary(i.settings), collection: i.collection, local: !!i.localFile,
        outputFolder: i.outputFolder,
      })),
      running: this.running,
      paused: this.paused,
    };
  }

  /** inputs: strings (URLs or file paths). settings: { format, resolutions, compression, hevc, wholePlaylist }. */
  add(inputs, settings, destination) {
    for (const raw of inputs) {
      const local = localFile(raw);
      const input = local ? local : normalize(raw.trim());
      const item = {
        id: randomUUID(), input, localFile: local, settings: JSON.parse(JSON.stringify(settings)),
        destination, outputFolder: destination,
        title: local ? path.parse(local).name : input,
        state: 'waiting', progress: 0, detail: 'Waiting', log: '',
        entryLo: 0, entryHi: 1, stepLo: 0, stepHi: 1,
      };
      item.collection = !local && (settings.wholePlaylist || isCollection(input));
      this.items.push(item);
    }
    this.changed();
    if (!this.paused) this.start();
  }

  remove(id) {
    const item = this.items.find(i => i.id === id);
    if (!item) return;
    if (item === this.current) { item.state = 'cancelled'; killTree(this.child); }
    this.items = this.items.filter(i => i !== item);
    this.changed();
  }

  retry(id) {
    const item = this.items.find(i => i.id === id);
    if (!item) return;
    Object.assign(item, { state: 'waiting', progress: 0, detail: 'Waiting' });
    this.changed();
    if (!this.paused) this.start();
  }

  clearFinished() {
    this.items = this.items.filter(i => i.state !== 'done' && i.state !== 'cancelled');
    this.changed();
  }

  togglePause() {
    if (this.paused || !this.running) {
      this.paused = false;
      this.start();
    } else {
      this.paused = true;
      if (this.current) { this.current.detail = 'Paused'; killTree(this.child); }
    }
    this.changed();
  }

  async start() {
    if (this.running) return;
    this.running = true;
    this.changed();
    let item;
    while (!this.paused && (item = this.items.find(i => i.state === 'waiting'))) {
      this.current = item;
      Object.assign(item, { state: 'running', log: '', progress: 0 });
      this.changed();
      let ok = false;
      try { ok = await this.process(item); } catch (e) { item.log += `${e.message}\n`; }
      if (item.state === 'running') {
        if (this.paused) {
          Object.assign(item, { state: 'waiting', detail: 'Paused' });
        } else {
          item.state = ok ? 'done' : 'failed';
          if (ok) item.progress = 1;
          if (ok && !item.collection && item.detail !== 'Already downloaded') item.detail = 'Done';
          if (!ok) item.detail = 'Failed — see log';
        }
      }
      this.current = null;
      this.changed();
    }
    this.running = false;
    this.changed();
  }

  aborted(item) { return this.paused || item.state !== 'running'; }

  // --- progress scoping (channel entries split 0…1, steps split each entry)
  setEntry(item, i, n) { item.entryLo = i / Math.max(n, 1); item.entryHi = (i + 1) / Math.max(n, 1); this.setStep(item, 0, 1); }
  setStep(item, a, b) {
    const span = item.entryHi - item.entryLo;
    item.stepLo = item.entryLo + span * a; item.stepHi = item.entryLo + span * b;
    item.progress = item.stepLo; this.changed();
  }
  report(item, p) { item.progress = item.stepLo + (item.stepHi - item.stepLo) * Math.min(Math.max(p, 0), 1); this.changed(); }
  logLine(item, line) { item.log += line + '\n'; if (item.log.length > 200000) item.log = item.log.slice(-150000); this.changed(); }

  async exec(item, exe, args, onLine) {
    if (this.aborted(item)) return -1;
    const r = run(exe, args, { env: this.tools.env, onLine });
    this.child = r.child;
    const code = await r.code;
    this.child = null;
    return code;
  }

  // --- pipelines

  async process(item) {
    const ff = this.tools.find('ffmpeg'), probe = this.tools.find('ffprobe');
    if (!ff || !probe) { this.logLine(item, 'ffmpeg is not installed.'); return false; }
    const t = { yt: this.tools.find('yt-dlp'), ff, probe };
    if (item.localFile) return this.processLocal(item, t);
    if (!t.yt) { this.logLine(item, 'yt-dlp is not installed.'); return false; }
    return item.collection ? this.processCollection(item, t) : this.processURL(item, item.input, item.destination, t);
  }

  async processCollection(item, t) {
    item.detail = 'Reading list…'; this.changed();
    const entries = [];
    let listTitle = '';
    await this.exec(item, t.yt, ['--flat-playlist', '--yes-playlist', '--ignore-errors',
      '--print', '%(id)s\t%(url,webpage_url)s\t%(title)s\t%(playlist_title)s', item.input], line => {
      const f = line.split('\t');
      if (f.length < 4 || !f[1].includes('://')) { this.logLine(item, line); return; }
      entries.push({ id: f[0], url: f[1], title: f[2] === 'NA' ? '' : f[2] });
      if (!listTitle && f[3] !== 'NA') listTitle = f[3];
      item.detail = `Reading list… ${entries.length}`; this.changed();
    });
    if (this.aborted(item)) return false;
    if (!entries.length) { this.logLine(item, 'No videos found.'); return false; }

    listTitle = listTitle.replace(/ - (Videos|Shorts|Live)$/, '') || 'Playlist';
    const dir = path.join(item.destination, safeName(listTitle));
    await fsp.mkdir(dir, { recursive: true });
    item.outputFolder = dir;
    item.title = `${listTitle} — ${entries.length} item${entries.length === 1 ? '' : 's'}`;

    // Same "already downloaded" list as the Mac app, so folders work on both.
    const archive = path.join(dir, `.downloader-${archiveTag(item.settings)}.txt`);
    const done = new Set((await fsp.readFile(archive, 'utf8').catch(() => '')).split('\n').filter(Boolean));

    let failures = 0, skipped = 0;
    for (const [i, e] of entries.entries()) {
      if (this.aborted(item)) return false;
      this.setEntry(item, i, entries.length);
      const name = e.title || e.url;
      if (done.has(e.id)) { skipped++; continue; }
      item.detail = `Video ${i + 1} of ${entries.length} · ${name}`;
      this.logLine(item, `— ${i + 1}/${entries.length}: ${name}`);
      if (await this.processURL(item, e.url, dir, t)) {
        done.add(e.id);
        await fsp.writeFile(archive, [...done].sort().join('\n') + '\n');
      } else if (!this.aborted(item)) failures++;
    }
    if (this.aborted(item)) return false;
    let s = `${entries.length - failures - skipped} downloaded`;
    if (skipped) s += ` · ${skipped} already had`;
    if (failures) s += ` · ${failures} failed`;
    item.detail = s;
    return failures === 0;
  }

  async processURL(item, url, dir, t) {
    const s = item.settings;
    const base = ['--newline', '--no-mtime', '--embed-metadata', '--no-playlist', '--ffmpeg-location', path.dirname(t.ff)];
    const say = d => { if (!item.collection) { item.detail = d; this.changed(); } };

    if (s.format === 'mp3') {
      say('Downloading audio…');
      this.setStep(item, 0, 1);
      return this.ytdlp(item, t.yt, [...base, '-P', dir, '-o', '%(title)s.%(ext)s',
        '-x', '--audio-format', 'mp3', '--audio-quality', '0', '--embed-thumbnail', url]);
    }

    if (s.compression === 'none') {
      let ok = true;
      const res = sortedRes(s);
      for (const [i, r] of res.entries()) {
        if (this.aborted(item)) return false;
        this.setStep(item, i / res.length, (i + 1) / res.length);
        say(`Downloading ${resLabel(r)}…`);
        const cap = r === 0 ? '' : `[height<=${r}]`;
        const args = [...base, '-P', dir, '-o', '%(title)s [%(height)sp].%(ext)s',
          '-f', `bv*${cap}[vcodec^=avc1]+ba[ext=m4a]/bv*${cap}[ext=mp4]+ba[ext=m4a]/bv*${cap}+ba/b${cap}/bv*+ba/b`,
          '--merge-output-format', 'mp4', '--remux-video', 'mp4', url];
        if (!(await this.ytdlp(item, t.yt, args))) ok = false;
      }
      return ok;
    }

    // Re-encode: download the best needed quality once, then encode each version.
    const tmp = await fsp.mkdtemp(path.join(os.tmpdir(), 'Downloader-'));
    try {
      const maxH = s.resolutions.includes(0) ? null : Math.max(...s.resolutions);
      const cap = maxH ? `[height<=${maxH}]` : '';
      say('Downloading source…');
      this.setStep(item, 0, 0.35);
      const ok = await this.ytdlp(item, t.yt, [...base, '-P', tmp, '-o', '%(title)s.%(ext)s',
        '-f', `bv*${cap}+ba/b${cap}/bv*+ba/b`, '--merge-output-format', 'mkv', url]);
      if (!ok) return false;
      const media = (await fsp.readdir(tmp)).filter(f => !/\.(part|ytdl|json|jpg|webp|png)$/i.test(f));
      if (!media.length) { this.logLine(item, 'Downloaded file not found.'); return false; }
      return await this.encodeVersions(item, path.join(tmp, media[0]), dir, t, 0.35); // await: keep tmp until encoding is done
    } finally {
      await fsp.rm(tmp, { recursive: true, force: true });
    }
  }

  async processLocal(item, t) {
    if (item.settings.format === 'mp3') {
      item.detail = 'Converting to MP3…'; this.changed();
      const out = path.join(item.destination, path.parse(item.localFile).name + '.mp3');
      const info = await this.probe(item, item.localFile, t.probe);
      return this.ffmpeg(item, t.ff, ['-i', item.localFile, '-vn', '-c:a', 'libmp3lame', '-q:a', '0', out], info.duration);
    }
    return this.encodeVersions(item, item.localFile, item.destination, t, 0);
  }

  async encodeVersions(item, file, dir, t, stepFrom) {
    const s = item.settings;
    const info = await this.probe(item, file, t.probe);
    if (!info.height) { this.logLine(item, `No video stream in ${path.basename(file)}`); return false; }
    const title = path.parse(file).name;
    const comp = COMPRESSION[s.compression === 'none' ? 'high' : s.compression];

    const heights = [];
    for (const r of sortedRes(s)) {
      if (r !== 0 && r > info.height) { this.logLine(item, `Skipped ${resLabel(r)}: source is only ${info.height}p`); continue; }
      const h = r === 0 ? info.height : r;
      if (!heights.includes(h)) heights.push(h);
    }
    if (!heights.length) {
      this.logLine(item, `All chosen resolutions are larger than the source — using the source size (${info.height}p).`);
      heights.push(info.height);
    }

    let ok = true;
    for (const [i, h] of heights.entries()) {
      if (this.aborted(item)) return false;
      const span = (1 - stepFrom) / Math.max(heights.length, 1);
      this.setStep(item, stepFrom + span * i, stepFrom + span * (i + 1));
      const tag = `${h}p-${comp.tag}${s.hevc ? '-hevc' : ''}`;
      const out = path.join(dir, `${title} [${tag}].mp4`);
      if (!item.collection) { item.detail = `Encoding ${h}p · ${comp.label}${s.hevc ? ' · H.265' : ''}…`; this.changed(); }

      const args = ['-i', file, '-map', '0:v:0', '-map', '0:a:0?', '-map_metadata', '0'];
      if (h !== info.height) args.push('-vf', `scale=-2:${h}`);
      args.push(...(s.hevc ? ['-c:v', 'libx265', '-tag:v', 'hvc1', '-x265-params', 'log-level=error'] : ['-c:v', 'libx264']));
      args.push('-preset', 'medium', '-crf', String(comp.crf[s.hevc ? 1 : 0]), '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-b:a', comp.audio, '-movflags', '+faststart', out);

      if (await this.ffmpeg(item, t.ff, args, info.duration)) this.logLine(item, `✓ ${path.basename(out)}`);
      else { ok = false; await fsp.rm(out, { force: true }); }
    }
    return ok;
  }

  // --- tool wrappers

  async ytdlp(item, yt, args) {
    const code = await this.exec(item, yt, args, line => {
      const m = line.match(/\[download\]\s+([\d.]+)%/);
      if (m) { this.report(item, Number(m[1]) / 100); return; }
      this.logLine(item, line);
      if (item.collection) return;
      if (line.startsWith('[download] Destination: ')) {
        item.title = path.parse(line.slice(24)).name.replace(/\.f\d+$/, '').replace(/ \[\d+p\]$/, '');
      }
      if (line.includes('has already been downloaded')) item.detail = 'Already downloaded';
      if (line.startsWith('[ExtractAudio]')) item.detail = 'Converting to MP3…';
      if (line.startsWith('[Merger]') || line.startsWith('[VideoRemuxer]')) item.detail = 'Merging…';
      this.changed();
    });
    return code === 0;
  }

  async ffmpeg(item, ff, args, duration) {
    const full = ['-hide_banner', '-loglevel', 'error', '-y', '-nostats', '-progress', 'pipe:1', ...args];
    const code = await this.exec(item, ff, full, line => {
      if (line.startsWith('out_time_us=')) {
        const us = Number(line.slice(12));
        if (duration > 0 && us >= 0) this.report(item, us / 1e6 / duration);
        return;
      }
      if (/^[a-z_]+=\S*$/.test(line)) return; // other -progress keys
      this.logLine(item, line);
    });
    return code === 0;
  }

  async probe(item, file, ffprobe) {
    const r = run(ffprobe, ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=height:format=duration',
      '-of', 'default=nw=1', file], { env: this.tools.env });
    await r.code;
    const h = r.output.match(/^height=(\d+)/m);
    const d = r.output.match(/^duration=([\d.]+)/m);
    return { height: h ? Number(h[1]) : null, duration: d ? Number(d[1]) : null };
  }
}

function localFile(line) {
  let s = line.trim().replace(/^["']|["']$/g, '');
  if (s.startsWith('file://')) { try { s = require('url').fileURLToPath(s); } catch { return null; } }
  if (s.startsWith('~')) s = path.join(os.homedir(), s.slice(1));
  if (!path.isAbsolute(s)) return null;
  try { return fs.statSync(s).isFile() ? s : null; } catch { return null; }
}

/** Splits pasted text into inputs: one per line, several URLs per line allowed. */
function splitInputs(text) {
  const out = [];
  for (const raw of text.split(/\r?\n/)) {
    const l = raw.trim();
    if (!l) continue;
    if (localFile(l)) { out.push(l); continue; }
    out.push(...l.split(/\s+/).filter(t => t.includes('://') || t.includes('.')));
  }
  return out;
}

// ---------------------------------------------------------------------------
// Version helpers

function isNewer(a, b) {
  const pa = String(a).split(/\D+/).filter(Boolean).map(Number);
  const pb = String(b).split(/\D+/).filter(Boolean).map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] || 0, y = pb[i] || 0;
    if (x !== y) return x > y;
  }
  return false;
}

async function latestTag(repo) {
  try {
    const res = await fetch(`https://api.github.com/repos/${repo}/releases/latest`, {
      headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'Downloader' },
    });
    if (!res.ok) return null;
    return (await res.json()).tag_name || null;
  } catch { return null; }
}

module.exports = { Tools, Queue, run, splitInputs, isNewer, latestTag, summary, isCollection, normalize, IS_WIN };
