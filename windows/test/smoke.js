// Headless end-to-end test of the engine, used by CI on Windows (and runnable on a Mac).
//   node test/smoke.js
//
// Required: tools install, local compression into several versions, MP3 conversion.
// Online (YouTube video + channel, Instagram): must pass too, except when the site refuses
// the machine as a bot (common on CI servers) — then it is reported as a warning.
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { Tools, Queue, run, isInstagramPost, normalize } = require('../engine');

const VIDEO = 'https://www.youtube.com/watch?v=jNQXAC9IVRw'; // "Me at the zoo", 19 s
const CHANNEL = 'https://www.youtube.com/@jawed';
const REEL = 'https://www.instagram.com/reel/Chunk8-jurw/?igsh=test'; // portrait 720×1280, silent
const VP9_REEL = 'https://www.instagram.com/reels/DhLzME9Rhn6/'; // separate streams only in VP9 → must still arrive as H.264
const CAROUSEL = 'https://www.instagram.com/p/BQ0eAlwhDrw/'; // three videos in one post
const BOT_CHECK = /confirm you.re not a bot|Sign in to confirm|HTTP Error 429/i;

const base = { format: 'mp4', resolutions: [0], compression: 'none', hevc: false, wholePlaylist: false };

function runQueue(queue) {
  return new Promise(resolve => {
    const check = () => { if (!queue.running) { queue.off('change', check); resolve(); } };
    queue.on('change', check);
    check();
  });
}

function listFiles(dir) {
  const files = [];
  const walk = d => fs.readdirSync(d, { withFileTypes: true }).forEach(e =>
    e.isDirectory() ? walk(path.join(d, e.name)) : files.push(path.relative(dir, path.join(d, e.name))));
  walk(dir);
  return files;
}

async function main() {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'downloader-smoke-'));
  const tools = new Tools(path.join(work, 'bin'));
  let failed = false;
  const fail = msg => { failed = true; console.log(`✗ ${msg}`); };

  // 0. Instagram links
  for (const [url, expected] of [
    ['instagram.com/reel/abc/?igsh=x', true], ['https://www.instagram.com/user/reel/abc', true],
    ['https://www.instagram.com/reels/abc/', true], ['https://www.instagram.com/share/reel/abc', true],
    ['https://www.instagram.com/user/', false], ['https://www.instagram.com/user/reels/', false],
    ['https://www.instagram.com/stories/user/123/', false], ['https://www.instagram.com/reels/audio/12/', false],
    ['https://notinstagram.com/p/abc', false],
  ]) if (isInstagramPost(url) !== expected) fail(`isInstagramPost(${url}) should be ${expected}`);
  if (normalize('instagram.com/reel/abc/?igsh=x') !== 'https://www.instagram.com/reel/abc/') fail('normalize Instagram link');

  // 1. Tools
  if (tools.canInstall) {
    console.log('Installing tools…');
    let last = '';
    await tools.install(p => { if (p.label !== last) { last = p.label; console.log(`  ${p.label}`); } });
  }
  const missing = tools.missing();
  if (missing.length) throw new Error(`Missing tools: ${missing.join(', ')}`);
  console.log('✓ Tools:', ['yt-dlp', 'ffmpeg', 'ffprobe', 'deno'].map(t => `${t}=${tools.find(t) ? 'ok' : '-'}`).join(' '));

  // 2. Local file → several compressed versions + MP3
  const out = path.join(work, 'out');
  fs.mkdirSync(out);
  const clip = path.join(work, 'Test Clip.mp4');
  const gen = run(tools.find('ffmpeg'), ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=25:duration=3',
    '-f', 'lavfi', '-i', 'sine=d=3', '-c:v', 'libx264', '-c:a', 'aac', '-shortest', clip], { env: tools.env });
  if (await gen.code !== 0) throw new Error('Could not create test clip: ' + gen.output);

  const local = new Queue(tools);
  local.add([clip], { ...base, resolutions: [720, 360], compression: 'small' }, out);
  local.add([clip], { ...base, resolutions: [1080], compression: 'balanced', hevc: true }, out); // larger than source → falls back to 720p
  local.add([clip], { ...base, format: 'mp3' }, out);
  await runQueue(local);
  for (const i of local.items) if (i.state !== 'done') fail(`local: ${i.title} — ${i.detail}\n${i.log}`);
  const localFiles = listFiles(out);
  for (const name of ['Test Clip [720p-small].mp4', 'Test Clip [360p-small].mp4', 'Test Clip [720p-balanced-hevc].mp4', 'Test Clip.mp3']) {
    if (localFiles.includes(name)) console.log(`✓ ${name}`); else fail(`missing ${name}`);
  }

  // 3. Online: YouTube video (MP3 + compressed) and a channel
  const online = new Queue(tools);
  const webOut = path.join(work, 'web');
  fs.mkdirSync(webOut);
  online.add([VIDEO], { ...base, format: 'mp3' }, webOut);
  online.add([VIDEO], { ...base, resolutions: [240], compression: 'balanced' }, webOut);
  online.add([CHANNEL], { ...base, resolutions: [360] }, webOut);
  await runQueue(online);
  const webFiles = listFiles(webOut);
  const botBlocked = online.items.some(i => BOT_CHECK.test(i.log));
  for (const i of online.items) console.log(`  ${i.state.padEnd(7)} ${i.title} — ${i.detail}`);
  const expectWeb = [/^Me at the zoo\.mp3$/, /^Me at the zoo \[240p-balanced\]\.mp4$/, /^jawed[\\/]Me at the zoo \[240p\]\.mp4$/];
  const webMissing = expectWeb.filter(re => !webFiles.some(f => re.test(f)));
  if (!webMissing.length) console.log('✓ YouTube video, compression and channel');
  else if (botBlocked) console.log('⚠ YouTube refused this machine as a bot — online part skipped.');
  else {
    fail(`online files missing: ${webMissing.join(', ')}`);
    for (const i of online.items) if (i.state !== 'done') console.log(i.log);
  }

  // 4. Online: Instagram Reel (compressed, sound-only) and a post with several videos
  const insta = new Queue(tools);
  const instaOut = path.join(work, 'instagram');
  fs.mkdirSync(instaOut);
  insta.add([REEL], { ...base, resolutions: [480], compression: 'small', wholePlaylist: true }, instaOut);
  insta.add([REEL], { ...base, format: 'mp3' }, instaOut);
  insta.add([VP9_REEL], { ...base }, instaOut);
  insta.add([CAROUSEL], { ...base }, instaOut);
  await runQueue(insta);
  for (const i of insta.items) console.log(`  ${i.state.padEnd(7)} ${i.title} — ${i.detail}`);
  if (insta.items.some(i => /^Not public/.test(i.detail) || BOT_CHECK.test(i.log))) {
    console.log('⚠ Instagram refused this machine — Instagram part skipped.');
  } else {
    const names = listFiles(instaOut).sort();
    const expected = ['BQ0dSaohpPW] [640x640', 'BQ0dT7RBFeF] [640x640', 'BQ0dTpOhuHT] [640x640', 'Chunk8-jurw] [480p-small']
      .map(n => `Video by instagram [${n}].mp4`).concat('Video by nick.zei [DhLzME9Rhn6] [720x1280].mp4');
    if (JSON.stringify(names) === JSON.stringify(expected) && insta.items[1].detail === 'This video has no sound') {
      const p = run(tools.find('ffprobe'), ['-v', 'error', '-show_entries', 'stream=codec_name', '-of', 'csv=p=0',
        path.join(instaOut, 'Video by nick.zei [DhLzME9Rhn6] [720x1280].mp4')], { env: tools.env });
      await p.code;
      if (/h264/.test(p.output) && /aac/.test(p.output)) console.log('✓ VP9 Reel saved as H.264 with sound');
      else fail(`VP9 Reel has streams: ${p.output}`);
      console.log('✓ Instagram Reel and post with several videos');
    } else {
      fail(`Instagram files: ${names.join(', ')}`);
      for (const i of insta.items) if (i.state !== 'done') console.log(i.log);
    }
  }

  fs.rmSync(work, { recursive: true, force: true });
  console.log(failed ? 'SMOKE TEST FAILED' : 'SMOKE TEST PASSED');
  process.exit(failed ? 1 : 0);
}

main().catch(e => { console.error(e); process.exit(1); });
