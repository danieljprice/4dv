// In-browser integration tests: decode and render the synthetic fixtures with the
// real engine and check pixels. Results go to window.testResults (and the page).
//
// Fixture frame (t, p): background hsv(p/5, 0.6, 0.55); a white bar at
// x in [t*624/59, +16) sweeps right with time (see python/fourdv/synth.py).
import { openURL } from '../lib/source.js';
import { Bundle4DV } from '../lib/bundle.js';
import { BlendRenderer } from '../lib/renderer.js';
import { PlaybackEngine } from '../lib/engine.js';
import { report } from './report.js';

const FIXTURES = '../../player/Tests/FourDVKitTests/Fixtures/';
const BACKGROUND = { 0: [140, 56, 56], 1: [123, 140, 56], 2: [56, 140, 89] };
const results = [];
const check = (name, ok, detail = '') => results.push({ name, ok: Boolean(ok), detail });
const near = (got, want, tol = 10) => want.every((w, i) => Math.abs(got[i] - w) <= tol);
const barX = (t) => Math.floor((t * 624) / 59);
/** Record the step in progress (the runner reports it if the page stalls). */
const step = (name) => { window.testProgress = name; };

async function openEngine(file) {
  step(`open ${file}`);
  const bundle = await Bundle4DV.open(await openURL(FIXTURES + file));
  const canvas = document.getElementById('c');
  canvas.width = bundle.manifest.video.width;
  canvas.height = bundle.manifest.video.height;
  return PlaybackEngine.open(bundle, new BlendRenderer(canvas));
}

/** Frame-accuracy and blending checks on one fixture. */
async function testFixture(file) {
  const e = await openEngine(file);
  const px = (x, y) => e.renderer.pixel(x, y).slice(0, 3);
  check(`${file}: opens on frame 0, stream 0`, e.frameIndex === 0 && near(px(600, 300), BACKGROUND[0]), px(600, 300));
  for (const t of [37, 1, 30, 8, 59]) {   // forwards, backwards across keyframes, to the end
    step(`${file}: seek ${t}`);
    await e.seek(t);
    const bar = px(barX(t) + 14, 300), before = px(barX(t) - 4, 300);
    check(`${file}: seek to ${t} shows frame ${t}`, e.frameIndex === t && bar[1] > 225 && before[1] < 225,
          { bar, before });
  }
  e.setParam((e.axis.us[1] + e.axis.us[2]) / 2);
  const mid = BACKGROUND[1].map((c, i) => (c + BACKGROUND[2][i]) / 2);
  check(`${file}: halfway between streams 1 and 2 blends 50/50`, near(px(600, 300), mid), px(600, 300));
  return e;
}

async function testPlayback(e) {
  step('playback');
  await e.seek(0);
  e.play();
  await new Promise((r) => setTimeout(r, 1000));
  const at1x = e.frameIndex;
  e.fastForward(); e.fastForward();   // 5x
  await new Promise((r) => setTimeout(r, 600));
  const at5x = e.frameIndex;
  e.pause();
  check('playback keeps time at 1x (~10 frames/s)', Math.abs(at1x - 10) <= 3, at1x);
  check('5x scan advances ~30 frames in 0.6 s', Math.abs(at5x - at1x - 30) <= 8, at5x - at1x);
}

/** At normal speed the audio clock drives the frames; pausing silences it. */
async function testAudio() {
  step('audio');
  const e = await openEngine('synth-audio.4dv');
  check('audio track loaded', e.audio !== null);
  await e.seek(20);
  e.play();
  await new Promise((r) => setTimeout(r, 1000));
  const t = e.audio.currentTime, playing = !e.audio.paused, frame = e.frameIndex;
  check('audio plays from the current frame', playing && t > 2.6 && t < 3.4, { t, playing });
  check('frames follow the audio clock', Math.abs(frame - Math.floor(t * 10)) <= 2, { frame, t });
  e.fastForward();
  check('audio is silenced while scanning', e.audio.paused);
  e.pause();
  check('audio stops on pause', e.audio.paused);
  e.close();
}

/** The player page in presentation mode opens at the linked p and t; PageDown steps a stream. */
async function testPresentation() {
  step('presentation mode');
  const frame = document.createElement('iframe');
  frame.width = 640;
  frame.height = 360;
  frame.src = `../index.html?present=1&src=/player/Tests/FourDVKitTests/Fixtures/synth.4dv&p=10&t=3`;
  const loaded = new Promise((r) => frame.addEventListener('load', r, { once: true }));
  document.body.append(frame);
  await loaded;
  const win = frame.contentWindow, doc = frame.contentDocument;
  await win.fourdvReady;
  const e = win.fourdv?.engine;
  check('presentation: player open, welcome screen hidden', e && doc.getElementById('welcome').hidden
        && doc.body.classList.contains('present'));
  if (!e) return;
  check('presentation: starts at p=10 (stream 2), t=3 s (frame 30)',
        Math.abs(e.paramValue - 10) < 1e-9 && e.frameIndex === 30, { p: e.paramValue, frame: e.frameIndex });
  check('presentation: controls hidden until the mouse moves', doc.body.classList.contains('idle'));
  const key = (k) => doc.dispatchEvent(new win.KeyboardEvent('keydown', { key: k, bubbles: true }));
  key('PageDown');
  check('presentation: PageDown steps up one stream', Math.abs(e.paramValue - 10 ** 1.5) < 1e-6, e.paramValue);
  key('ArrowRight');
  await e.busy;
  key('Home');
  await e.busy;
  check('presentation: Home returns to the start', Math.abs(e.paramValue - 10) < 1e-9 && e.frameIndex === 30,
        { p: e.paramValue, frame: e.frameIndex });
  e.close();
  frame.remove();
}

try {
  await testPresentation();
  await testAudio();
  const e = await testFixture('synth.4dv');
  await testPlayback(e);
  e.close();
  const av1 = await VideoDecoder.isConfigSupported({ codec: 'av01.0.04M.08' });
  if (av1.supported) (await testFixture('synth-av1.4dv')).close();
  else check('AV1 (skipped: no decoder in this browser)', true);
} catch (err) {
  check('exception', false, String(err.stack ?? err));
}
window.testResults = results;
report('browser-tests', results);
document.getElementById('out').textContent = results.map(
  (r) => `${r.ok ? 'PASS' : 'FAIL'} ${r.name} ${r.ok ? '' : JSON.stringify(r.detail)}`).join('\n');
