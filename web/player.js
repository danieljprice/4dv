// 4DV web player UI: opens a file (picker, drag and drop, or ?src=URL), then
// drives the playback engine with QuickTime-style controls and keyboard shortcuts.
// With ?present=1 it becomes a chrome-free presentation view (see lib/options.js).
import { BlobSource, openURL } from './lib/source.js';
import { Bundle4DV } from './lib/bundle.js';
import { BlendRenderer } from './lib/renderer.js';
import { PlaybackEngine } from './lib/engine.js';
import { parseOptions } from './lib/options.js';

const $ = (id) => document.getElementById(id);
const IDLE_MS = 2500;   // HUD fades after this long without mouse movement while playing
const opts = parseOptions(location.search);
let engine = null;
let hideTimer = null;
let idleTimer = null;
let start = null;       // { u, frame }: where the movie opened, restored by the Home key

/** Open a .4dv from a byte source and start showing it. */
async function open(source, name) {
  try {
    if (!('VideoDecoder' in window)) throw new Error('this browser does not support WebCodecs');
    const bundle = await Bundle4DV.open(source);
    const { width, height } = bundle.manifest.video;
    const canvas = $('video');
    canvas.width = width;
    canvas.height = height;
    engine?.close();
    engine = await PlaybackEngine.open(bundle, new BlendRenderer(canvas));
    engine.addEventListener('change', updateUI);
    fitToWindow(width / height);
    setupParameter();
    document.title = `${name} – 4DV Player`;
    $('welcome').hidden = true;
    $('player').hidden = false;
    start = { u: engine.paramU, frame: 0 };
    updateUI();
    window.fourdv = { engine };   // handle for tests and the console
  } catch (e) {
    showError(name, e);
  }
}

function showError(name, e) {
  $('error').textContent = `Could not open ${name}: ${e.message}`;
  $('welcome').hidden = false;   // hidden from the start in presentation mode
  console.error(e);
}

/** Size the player to the movie's aspect ratio, fitted to the window. */
function fitToWindow(aspect) {
  const p = $('player');
  p.style.aspectRatio = String(aspect);
  p.style.width = `min(100vw, calc(100vh * ${aspect}))`;
}

/** Apply the starting parameter value, time, loop and autoplay from the URL. */
async function applyStart() {
  if (!engine) return;
  if (opts.p !== null) engine.setValue(opts.p);
  if (opts.loop !== null) engine.loop = opts.loop;
  if (opts.t !== null) await engine.seekTime(opts.t);
  start = { u: engine.paramU, frame: engine.requested };
  if (opts.autoplay) engine.play();
  updateUI();
}

/** Return to the starting parameter value and time. */
function goToStart() {
  engine.setParam(start.u);
  return engine.seek(start.frame);
}

function toggleFullscreen() {
  if (document.fullscreenElement) document.exitFullscreen();
  else $('player').requestFullscreen?.().catch(() => {});
}

function setupParameter() {
  const slider = $('param'), axis = engine.axis;
  slider.min = axis.uMin;
  slider.max = axis.uMax;
  slider.value = engine.paramU;
  slider.hidden = axis.us.length < 2;
  $('param-name').textContent = engine.manifest.parameter.name;
}

// ---- UI state

const clock = (t) => {
  t = Math.max(t, 0);
  return `${Math.floor(t / 60)}:${(t % 60).toFixed(1).padStart(4, '0')}`;
};
const fmt = (x) => Number(x.toPrecision(3)).toString();
/** "12 µm", but "30°" (no space before angle symbols). */
const withUnits = (v, u) => (!u ? v : /^[°′″]/.test(u) ? `${v}${u}` : `${v} ${u}`);

/** Signed time value to 3 significant figures with units, e.g. "−42,100 yr". */
const physical = (x, u) => {
  const v = Number(x.toPrecision(3));
  const s = `${v > 0 ? '+' : v < 0 ? '−' : ''}${Math.abs(v).toLocaleString('en-US')}`;
  return withUnits(s, u);
};

/** Physical time of the current and last frames when the manifest gives time values. */
function physicalTime(e) {
  const { values, units } = e.manifest.time;
  if (!Array.isArray(values) || !values.length) return null;
  const now = values[Math.min(Math.max(e.frameIndex, 0), values.length - 1)];
  return { now: physical(now, units), end: physical(values[values.length - 1], units) };
}

function updateUI() {
  const e = engine;
  $('player').classList.toggle('playing', e.playing);
  $('loop').setAttribute('aria-pressed', String(e.loop));
  $('rate').textContent = e.playing && e.rate !== 1 ? `${e.rate < 0 ? '−' : ''}${Math.abs(e.rate)}×` : '';
  const elapsed = e.frameIndex / e.fps, duration = e.frameCount / e.fps;
  const pt = physicalTime(e);
  $('elapsed').textContent = pt ? pt.now : clock(elapsed);
  $('remaining').textContent = pt ? pt.end : `-${clock(duration - elapsed)}`;
  if (!$('timeline').classList.contains('dragging')) showProgress(e.frameIndex / Math.max(e.frameCount - 1, 1));
  $('param').value = e.paramU;
  $('param-value').textContent = withUnits(fmt(e.paramValue), e.manifest.parameter.units);
  if (!e.playing) revealHUD();
}

function showProgress(f) {
  $('progress').style.width = `${f * 100}%`;
  $('knob').style.left = `${f * 100}%`;
}

// ---- HUD visibility (shown while paused, on mouse movement, and while hovered)

function revealHUD() {
  if (opts.present) return;   // presentation mode: only the mouse brings the controls back
  $('hud').classList.remove('hidden');
  clearTimeout(hideTimer);
  hideTimer = setTimeout(() => {
    if (engine?.playing && !$('hud').matches(':hover')) $('hud').classList.add('hidden');
  }, IDLE_MS);
}

/** Presentation mode: show the controls and cursor, then hide them after IDLE_MS unless hovered. */
function wake() {
  document.body.classList.remove('idle');
  clearTimeout(idleTimer);
  idleTimer = setTimeout(() => {
    if (!document.querySelector('#player .glass:hover')) document.body.classList.add('idle');
  }, IDLE_MS);
}

if (opts.present) {
  document.body.classList.add('present', 'idle');
  $('welcome').hidden = true;
  $('fs-hint').hidden = false;
  document.addEventListener('mousemove', wake);
  document.addEventListener('fullscreenchange', () => { $('fs-hint').hidden = true; });
} else {
  $('player').addEventListener('mousemove', revealHUD);
  $('player').addEventListener('mouseleave', () => { if (engine?.playing) $('hud').classList.add('hidden'); });
}

// ---- controls

$('play').addEventListener('click', () => engine.togglePlay());
$('rewind').addEventListener('click', () => engine.rewind());
$('forward').addEventListener('click', () => engine.fastForward());
$('loop').addEventListener('click', () => { engine.loop = !engine.loop; updateUI(); });
$('param').addEventListener('input', (ev) => engine.setParam(Number(ev.target.value)));

// Timeline: click to jump, drag to scrub (playback pauses while dragging, then resumes)
{
  const tl = $('timeline');
  let resume = false;
  const scrub = (ev) => {
    const r = tl.getBoundingClientRect();
    const f = Math.min(Math.max((ev.clientX - r.left) / r.width, 0), 1);
    showProgress(f);
    engine.seek(f * (engine.frameCount - 1));
  };
  tl.addEventListener('pointerdown', (ev) => {
    tl.setPointerCapture(ev.pointerId);
    tl.classList.add('dragging');
    resume = engine.playing;
    if (resume) engine.pause();
    scrub(ev);
  });
  tl.addEventListener('pointermove', (ev) => { if (tl.classList.contains('dragging')) scrub(ev); });
  tl.addEventListener('pointerup', () => {
    tl.classList.remove('dragging');
    if (resume) engine.play();
  });
}

// QuickTime Player keyboard shortcuts, plus up/down (and a presentation clicker's
// PageDown/PageUp) for the parameter, F for full screen and Home for the start
document.addEventListener('keydown', (ev) => {
  if (!engine || ev.metaKey || ev.ctrlKey) return;
  const e = engine, alt = ev.altKey;
  const actions = {
    ' ': () => e.togglePlay(),
    j: () => e.rewind(),
    k: () => e.pause(),
    l: () => (e.playing && e.rate > 0 ? e.fastForward() : e.play()),
    ArrowLeft: () => (alt ? e.seek(0) : e.stepFrames(-1)),
    ArrowRight: () => (alt ? e.seek(e.frameCount - 1) : e.stepFrames(1)),
    ArrowDown: () => e.stepStreams(-1),
    ArrowUp: () => e.stepStreams(1),
    PageDown: () => e.stepStreams(1),
    PageUp: () => e.stepStreams(-1),
    Home: goToStart,
    f: toggleFullscreen,
  };
  const act = actions[ev.key.length === 1 ? ev.key.toLowerCase() : ev.key];
  if (act && !(alt && ev.key.length === 1)) {
    ev.preventDefault();
    act();
    revealHUD();
  }
});

// ---- opening files

$('file-input').addEventListener('change', (ev) => {
  const f = ev.target.files[0];
  if (f) open(new BlobSource(f), f.name);
});

document.addEventListener('dragover', (ev) => { ev.preventDefault(); document.body.classList.add('dragging'); });
document.addEventListener('dragleave', () => document.body.classList.remove('dragging'));
document.addEventListener('drop', (ev) => {
  ev.preventDefault();
  document.body.classList.remove('dragging');
  const f = ev.dataTransfer.files[0];
  if (f) open(new BlobSource(f), f.name);
});

// ?src=URL opens a file from the web (read with range requests when the server allows)
const { src } = opts;
if (src) {
  const name = decodeURIComponent(src.split('/').pop());
  window.fourdvReady = openURL(src).then((s) => open(s, name), (e) => showError(name, e))
    .then(applyStart);
}
