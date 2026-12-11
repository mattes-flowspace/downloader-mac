'use strict';

const $ = id => document.getElementById(id);
// `api` is provided by preload.js (window.api)

const RESOLUTIONS = [0, 2160, 1440, 1080, 720, 480, 360];
const resLabel = r => (r === 0 ? 'Best' : `${r}p`);
const TAGS = { none: '', high: 'hq', balanced: 'balanced', small: 'small' };

// ---------------------------------------------------------------------------
// Settings (remembered between launches)

const settings = Object.assign(
  { format: 'mp4', resolutions: [0], compression: 'none', hevc: false, wholePlaylist: false, folder: null },
  JSON.parse(localStorage.getItem('settings') || '{}'),
);
const save = () => localStorage.setItem('settings', JSON.stringify(settings));
const jobSettings = () => ({
  format: settings.format, resolutions: settings.resolutions, compression: settings.compression,
  hevc: settings.hevc, wholePlaylist: settings.wholePlaylist,
});

function bindSwitch(id, get, set) {
  const el = $(id);
  el.addEventListener('click', e => {
    const b = e.target.closest('button');
    if (b) { set(b.dataset.v); save(); renderSettings(); }
  });
  el._sync = () => el.querySelectorAll('button').forEach(b => b.classList.toggle('on', b.dataset.v === get()));
}

bindSwitch('format', () => settings.format, v => (settings.format = v));
bindSwitch('compression', () => settings.compression, v => (settings.compression = v));
bindSwitch('codec', () => (settings.hevc ? 'hevc' : 'h264'), v => (settings.hevc = v === 'hevc'));

for (const r of RESOLUTIONS) {
  const b = document.createElement('button');
  b.className = 'res';
  b.textContent = resLabel(r);
  b.dataset.r = r;
  b.addEventListener('click', () => {
    const has = settings.resolutions.includes(r);
    if (has && settings.resolutions.length > 1) settings.resolutions = settings.resolutions.filter(x => x !== r);
    else if (!has) settings.resolutions = [...settings.resolutions, r];
    save(); renderSettings();
  });
  $('resolutions').appendChild(b);
}

$('playlist').addEventListener('change', e => { settings.wholePlaylist = e.target.checked; save(); });
$('change').addEventListener('click', async () => {
  const f = await api.chooseFolder(settings.folder);
  if (f) { settings.folder = f; save(); renderSettings(); }
});
$('open').addEventListener('click', () => api.openPath(settings.folder));

function renderSettings() {
  ['format', 'compression', 'codec'].forEach(id => $(id)._sync());
  document.querySelectorAll('.video-only').forEach(el => el.classList.toggle('hidden', settings.format !== 'mp4'));
  $('codec').classList.toggle('hidden', settings.compression === 'none');
  document.querySelectorAll('.res').forEach(b => b.classList.toggle('on', settings.resolutions.includes(Number(b.dataset.r))));
  $('playlist').checked = settings.wholePlaylist;
  $('folder').textContent = settings.folder || '';
  $('folder').title = settings.folder || '';
  $('hint').textContent = hint();
}

function hint() {
  if (settings.format === 'mp3') return 'Saved as “Title.mp3”, highest quality, with cover art.';
  const sorted = [...settings.resolutions].sort((a, b) => (b === 0) - (a === 0) || b - a);
  const first = sorted[0] === 0 ? '1080p' : resLabel(sorted[0]);
  if (settings.compression === 'none') return `Each resolution is downloaded as-is → “Title [${first}].mp4”.`;
  const tag = TAGS[settings.compression] + (settings.hevc ? '-hevc' : '');
  return `Downloaded once, re-encoded per resolution → “Title [${first}-${tag}].mp4”. Works on local files.`;
}

// ---------------------------------------------------------------------------
// Adding

function submit() {
  const text = $('link').value.trim();
  if (!text) return;
  api.add(text, jobSettings(), settings.folder);
  $('link').value = '';
}
$('add').addEventListener('click', submit);
$('link').addEventListener('keydown', e => { if (e.key === 'Enter') submit(); });
$('paste').addEventListener('click', async () => {
  const text = await navigator.clipboard.readText().catch(() => '');
  if (text.trim()) api.add(text, jobSettings(), settings.folder);
});
$('files').addEventListener('click', async () => {
  const paths = await api.chooseFiles();
  if (paths.length) api.addPaths(paths, jobSettings(), settings.folder);
});

// Drag & drop files anywhere on the window
let dragDepth = 0;
window.addEventListener('dragenter', e => { if (e.dataTransfer.types.includes('Files')) { dragDepth++; $('drop').classList.remove('hidden'); } });
window.addEventListener('dragleave', () => { if (--dragDepth <= 0) { dragDepth = 0; $('drop').classList.add('hidden'); } });
window.addEventListener('dragover', e => e.preventDefault());
window.addEventListener('drop', e => {
  e.preventDefault();
  dragDepth = 0;
  $('drop').classList.add('hidden');
  const paths = [...e.dataTransfer.files].map(f => api.pathForFile(f)).filter(Boolean);
  if (paths.length) api.addPaths(paths, jobSettings(), settings.folder);
  else {
    const text = e.dataTransfer.getData('text/plain');
    if (text) api.add(text, jobSettings(), settings.folder);
  }
});

// ---------------------------------------------------------------------------
// Queue

let state = { items: [] };
let selected = null;
let showLog = false;
const rows = new Map();

const ICONS = {
  retry: '<svg viewBox="0 0 12 12"><path d="M10 6a4 4 0 1 1-1.2-2.8M10 1.5v2.5H7.5"/></svg>',
  folder: '<svg viewBox="0 0 12 12"><path d="M1 3v7h10V4.5H5.5L4.5 3z"/></svg>',
  x: '<svg viewBox="0 0 12 12"><path d="M3 3l6 6M9 3l-6 6"/></svg>',
  play: '<svg viewBox="0 0 12 12"><path d="M3.5 2l7 4-7 4z"/></svg>',
  pause: '<svg viewBox="0 0 12 12"><path d="M3 2h2.2v8H3zM6.8 2H9v8H6.8z"/></svg>',
};

$('log-toggle').addEventListener('click', () => { showLog = !showLog; render(); });
$('clear').addEventListener('click', () => api.clearFinished());
$('pause').addEventListener('click', () => api.togglePause());

function makeRow(id) {
  const el = document.createElement('div');
  el.className = 'item';
  el.innerHTML = `
    <div class="top">
      <div class="lamp"></div>
      <div class="text">
        <div class="title"><span class="kind"></span><span class="t"></span></div>
        <div class="sub"><span class="tag"></span><span class="detail"></span></div>
      </div>
      <span class="pct"></span>
      <button class="icon retry" title="Retry">${ICONS.retry}</button>
      <button class="icon reveal" title="Show in folder">${ICONS.folder}</button>
      <button class="icon remove" title="Remove">${ICONS.x}</button>
    </div>
    <div class="bar"><div></div></div>`;
  el.addEventListener('click', e => {
    const item = state.items.find(i => i.id === id);
    if (!item) return;
    if (e.target.closest('.retry')) return api.retry(id);
    if (e.target.closest('.reveal')) return api.openPath(item.outputFolder);
    if (e.target.closest('.remove')) return api.remove(id);
    selected = id;
    render();
  });
  return el;
}

function renderQueue() {
  const list = $('list');
  const ids = new Set(state.items.map(i => i.id));
  for (const [id, el] of rows) if (!ids.has(id)) { el.remove(); rows.delete(id); }
  state.items.forEach((item, index) => {
    let el = rows.get(item.id);
    if (!el) { el = makeRow(item.id); rows.set(item.id, el); }
    if (list.children[index] !== el) list.insertBefore(el, list.children[index] || null);

    el.classList.toggle('selected', selected === item.id);
    el.querySelector('.lamp').className = `lamp ${item.state}`;
    el.querySelector('.kind').textContent = item.collection ? '▤' : item.local ? '◻' : '';
    el.querySelector('.t').textContent = item.title;
    el.querySelector('.title').title = item.title;
    el.querySelector('.tag').textContent = item.summary;
    el.querySelector('.detail').textContent = item.detail;
    const running = item.state === 'running';
    el.querySelector('.pct').textContent = running ? `${Math.round(item.progress * 100)}%` : '';
    el.querySelector('.bar').classList.toggle('hidden', !running);
    el.querySelector('.bar > div').style.width = `${item.progress * 100}%`;
    el.querySelector('.retry').classList.toggle('hidden', !['failed', 'cancelled'].includes(item.state));
    el.querySelector('.reveal').classList.toggle('hidden', !(item.state === 'done' || (item.collection && item.state !== 'waiting')));
    el.querySelector('.remove').title = running ? 'Cancel' : 'Remove';
  });

  const done = state.items.filter(i => i.state === 'done').length;
  $('count').textContent = state.items.length ? `${done}/${state.items.length}` : '';
  $('empty').classList.toggle('hidden', state.items.length > 0);
  $('list').classList.toggle('hidden', state.items.length === 0);
  $('clear').disabled = !state.items.some(i => i.state === 'done' || i.state === 'cancelled');

  const active = state.running && !state.paused;
  const anyWaiting = state.items.some(i => i.state === 'waiting');
  const pause = $('pause');
  pause.innerHTML = active ? ICONS.pause : ICONS.play;
  pause.classList.toggle('off', active);
  pause.disabled = !active && !anyWaiting;
  pause.title = active ? 'Pause queue' : 'Start queue';
}

function renderLog() {
  $('log-plate').classList.toggle('hidden', !showLog);
  $('log-toggle').textContent = showLog ? 'Hide Log' : 'Log';
  if (!showLog) return;
  const item = state.items.find(i => i.id === selected) || state.items.find(i => i.state === 'running') || state.items[state.items.length - 1];
  $('log-title').textContent = item ? `Log — ${item.title}` : 'Log';
  const pre = $('log');
  const atBottom = pre.scrollHeight - pre.scrollTop - pre.clientHeight < 20;
  const text = item ? item.log : 'No item selected';
  if (pre.textContent !== text) { pre.textContent = text; if (atBottom) pre.scrollTop = pre.scrollHeight; }
}

// ---------------------------------------------------------------------------
// Banners: tool setup, updates, messages

function banner({ quiet, text, meter, buttons = [], dismiss }) {
  const b = document.createElement('div');
  b.className = 'banner' + (quiet ? ' quiet' : '');
  b.innerHTML = '<span class="bdot"></span><span class="btext"></span>';
  b.querySelector('.btext').textContent = text;
  if (meter !== undefined) {
    const m = document.createElement('div');
    m.className = 'meter';
    m.innerHTML = `<div style="width:${Math.round(meter * 100)}%"></div>`;
    b.appendChild(m);
  }
  for (const [label, fn] of buttons) {
    const k = document.createElement('button');
    k.className = 'key';
    k.textContent = label;
    k.addEventListener('click', fn);
    b.appendChild(k);
  }
  if (dismiss) {
    const x = document.createElement('button');
    x.className = 'x';
    x.textContent = '✕';
    x.addEventListener('click', dismiss);
    b.appendChild(x);
  }
  return b;
}

function renderBanners() {
  const list = [];
  const s = state;
  if (s.setup?.label) {
    list.push({ text: `Setting up the download engine — ${s.setup.label}…`, meter: s.setup.fraction });
  } else if (s.setup?.error) {
    list.push({ text: `Couldn't set up the download engine: ${s.setup.error}`, buttons: [['Try Again', () => api.installTools()]] });
  } else if (s.missing?.length) {
    if (s.canInstallTools) list.push({ text: `Missing: ${s.missing.join(', ')}.`, buttons: [['Install', () => api.installTools()]] });
    else list.push({ text: `Missing: ${s.missing.join(', ')} — install with: brew install yt-dlp ffmpeg deno` });
  }
  if (s.busy) list.push({ text: s.busy });
  else {
    if (s.appDownload !== null && s.appDownload !== undefined) {
      list.push({ text: `Downloading Downloader ${s.appUpdate?.version || ''}…`, meter: s.appDownload });
    } else if (s.appUpdate) {
      list.push({
        text: `Downloader ${s.appUpdate.version} is available — you have ${s.appVersion}.`,
        buttons: [
          ['Release Notes', () => api.openUrl(`https://github.com/mattes-flowspace/downloader-mac/releases/tag/v${s.appUpdate.version}`)],
          ['Update & Restart', () => api.installAppUpdate()],
        ],
      });
    }
    if (s.engineLatest) {
      list.push({
        text: `yt-dlp ${s.engineLatest} is available — you have ${s.engineVersion}. Sites change often; updating keeps downloads working.`,
        buttons: [['Update yt-dlp', () => api.updateEngine()]],
      });
    }
  }
  if (s.message) list.push({ quiet: true, text: s.message, dismiss: () => api.dismissMessage() });

  const box = $('banners');
  const key = JSON.stringify(list.map(b => [b.text, b.meter !== undefined ? Math.round(b.meter * 100) : null]));
  if (box.dataset.key === key) return;
  box.dataset.key = key;
  box.replaceChildren(...list.map(banner));
}

function render() {
  renderQueue();
  renderLog();
  renderBanners();
  const v = [`v${state.appVersion || ''}`];
  if (state.engineVersion) v.push(`yt-dlp ${state.engineVersion}`);
  $('versions').textContent = v.join('  ·  ');
}

// ---------------------------------------------------------------------------

(async () => {
  if (!settings.folder) settings.folder = (await api.defaults()).folder;
  renderSettings();
  state = await api.state();
  render();
  api.onState(s => { state = s; render(); });
  $('link').focus();
})();
