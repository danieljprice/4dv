// Playback state for one .4dv file: time position, parameter position and the
// play clock. Every stream is decoded in lockstep, so moving the parameter only
// re-blends frames that are already decoded. At normal speed the audio track (if
// any) is the clock, keeping lips in sync. Fires 'change' when state changes.
import { StreamDecoder } from './decoder.js';

/** Scan speeds stepped through by repeated fast-forward / rewind (as in QuickTime). */
export const SCAN_RATES = [2, 5, 10, 30, 60];

export class PlaybackEngine extends EventTarget {
  static async open(bundle, renderer) {
    const fps = bundle.manifest.time.frameRate;
    const decoders = await Promise.all(bundle.manifest.streams.map(
      async (_, i) => StreamDecoder.create(await bundle.streamBytes(i), fps)));
    const audioBytes = await bundle.audioBytes();
    const audio = audioBytes && new Audio(URL.createObjectURL(new Blob([audioBytes], { type: 'audio/mp4' })));
    const engine = new PlaybackEngine(bundle, decoders, renderer, audio);
    await engine.seek(0);
    return engine;
  }

  constructor(bundle, decoders, renderer, audio = null) {
    super();
    this.audio = audio;           // HTMLAudioElement, played at normal speed only
    this.bundle = bundle;
    this.manifest = bundle.manifest;
    this.axis = bundle.axis;
    this.decoders = decoders;
    this.renderer = renderer;
    this.frameCount = this.manifest.time.frameCount;
    this.fps = this.manifest.time.frameRate;
    this.frameIndex = 0;          // frame on screen
    this.paramU = this.axis.uMin; // parameter position in scale space
    this.playing = false;
    this.rate = 1;                // playback speed; negative plays backwards
    this.loop = true;
    this.frames = [];             // current VideoFrame of every stream
    this.requested = 0;           // most recently requested frame
    this.pending = null;          // request waiting for the decoders
    this.busy = null;             // promise of the decode in progress
    this.anchor = { frame: 0, time: 0 };
  }

  get paramValue() { return this.axis.value(this.paramU); }
  get bracket() { return this.axis.bracket(this.paramU); }

  setParam(u) {
    this.paramU = Math.min(Math.max(u, this.axis.uMin), this.axis.uMax);
    this.draw();
    this.changed();
  }

  /** Move the parameter to `value`, given in the manifest's own units (clamped to the axis). */
  setValue(value) {
    const belowLog = this.axis.scale === 'log' && value <= 0;   // no logarithm: take the low end
    this.setParam(belowLog ? this.axis.uMin : this.axis.u(value));
  }

  /** Show the frame at `seconds` from the start; resolves when it is on screen. */
  seekTime(seconds) { return this.seek(seconds * this.fps); }

  /** Move the parameter to the neighbouring keyframe stream. */
  stepStreams(delta) {
    const k = Math.min(Math.max(this.axis.nearestIndex(this.paramU) + delta, 0), this.axis.us.length - 1);
    this.setParam(this.axis.us[k]);
  }

  togglePlay() { this.playing ? this.pause() : this.play(); }

  play(rate = 1) {
    if (!this.playing && rate > 0 && this.requested >= this.frameCount - 1 && !this.loop) this.request(0);
    this.rate = rate;
    this.anchor = { frame: this.requested, time: performance.now() };
    if (!this.playing) {
      this.playing = true;
      requestAnimationFrame(() => this.tick());
    }
    this.syncAudio();
    this.changed();
  }

  pause() {
    this.playing = false;
    this.rate = 1;
    this.syncAudio();
    this.changed();
  }

  /** Scan forward, faster with each call: 2x, 5x, 10x, 30x, 60x. */
  fastForward() { this.play(nextRate(this.playing && this.rate > 1 ? this.rate : null)); }

  /** Scan backwards, faster with each call. */
  rewind() { this.play(-nextRate(this.playing && this.rate < 0 ? -this.rate : null)); }

  /** Show frame `index`; resolves when it is on screen. */
  seek(index) {
    const i = Math.min(Math.max(Math.round(index), 0), this.frameCount - 1);
    if (this.playing) this.anchor = { frame: i, time: performance.now() };
    const shown = this.request(i);
    this.syncAudio();
    return shown;
  }

  stepFrames(delta) {
    this.pause();
    return this.seek(this.requested + delta);
  }

  /** Release decoders and frames. */
  close() {
    this.pause();
    if (this.audio) URL.revokeObjectURL(this.audio.src);
    this.frames.forEach((f) => f?.close());
    this.decoders.forEach((d) => d.close());
  }

  // ---- internals

  /** Advance to the frame due now by the play clock (dropping frames if decoding lags). */
  tick() {
    if (!this.playing) return;
    const elapsed = (performance.now() - this.anchor.time) / 1000;
    let target;
    if (this.audio?.ended && this.rate === 1) target = this.frameCount;   // audio ran out: at the end
    else if (this.audioClock()) target = Math.floor(this.audio.currentTime * this.fps);
    else target = this.anchor.frame + Math.floor(elapsed * this.fps * this.rate);
    if (target >= this.frameCount || target < 0) {
      if (!this.loop) {
        this.request(Math.min(Math.max(target, 0), this.frameCount - 1));
        this.pause();
        return;
      }
      target = target < 0 ? this.frameCount - 1 : 0;
      this.anchor = { frame: target, time: performance.now() };
      this.requested = target;
      this.syncAudio();
    }
    if (target !== this.requested) this.request(target);
    requestAnimationFrame(() => this.tick());
  }

  /** Decode frame i of every stream; requests made meanwhile are coalesced to the latest. */
  request(i) {
    this.requested = i;
    this.pending = i;
    if (!this.busy) this.busy = this.pump().finally(() => { this.busy = null; });
    return this.busy;
  }

  async pump() {
    while (this.pending !== null) {
      const i = this.pending;
      this.pending = null;
      const frames = await Promise.all(this.decoders.map((d) => d.frame(i)));
      frames.forEach((f, k) => {
        if (!f) return;   // keep the previous frame if a stream could not deliver
        this.frames[k]?.close();
        this.frames[k] = f;
      });
      this.frameIndex = i;
      this.draw();
      this.changed();
    }
  }

  /** True while the audio is playing and drives the clock (normal-speed playback). */
  audioClock() {
    return Boolean(this.audio && this.playing && this.rate === 1 && !this.audio.paused);
  }

  /** Play the audio from the requested frame at normal speed; silence it otherwise. */
  syncAudio() {
    if (!this.audio) return;
    if (this.playing && this.rate === 1) {
      this.audio.currentTime = this.requested / this.fps;
      // autoplay may be refused (no user gesture yet): the frame clock carries on alone
      this.audio.play().catch(() => {});
    } else {
      this.audio.pause();
    }
  }

  draw() {
    const b = this.bracket;
    this.renderer.draw(this.frames[b.lower], this.frames[b.upper], b.t,
                       this.manifest.parameter.blendSpace === 'linear');
  }

  changed() { this.dispatchEvent(new Event('change')); }
}

function nextRate(current) {
  if (current === null) return SCAN_RATES[0];
  return SCAN_RATES.find((r) => r > current) ?? SCAN_RATES[SCAN_RATES.length - 1];
}
