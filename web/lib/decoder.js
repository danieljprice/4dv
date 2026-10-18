// Frame-accurate decoder for one MP4 stream using WebCodecs.
//
// Samples are fed in decode order from the keyframe at or before the requested
// frame; decoded frames ahead of the request are kept for sequential playback.
// Jumping backwards, or forward past a later keyframe, restarts from that keyframe.
import { demuxMP4 } from './mp4.js';

const LOOKAHEAD = 12;   // decoded frames kept beyond the one requested
const MAX_QUEUE = 6;    // samples in flight in the decoder before waiting for output

export class StreamDecoder {
  /** @param bytes Uint8Array of an MP4 file; fps the 4DV frame rate */
  static async create(bytes, fps) {
    const track = demuxMP4(bytes);
    const config = { codec: track.codec, description: track.description,
                     codedWidth: track.width, codedHeight: track.height, optimizeForLatency: true };
    const support = await VideoDecoder.isConfigSupported(config);
    if (!support.supported) {
      throw new Error(track.codec.startsWith('av01')
        ? 'this browser cannot decode AV1 through WebCodecs (Safari 27 cannot, even on Macs with ' +
          'AV1 hardware); use an H.264 version of the file, which plays in every browser'
        : `this browser cannot decode '${track.codec}' video`);
    }
    return new StreamDecoder(bytes, track, config, fps);
  }

  constructor(bytes, track, config, fps) {
    this.bytes = bytes;
    this.config = config;
    this.samples = track.samples.map((s) => ({ ...s, frame: Math.round(s.time * fps) }));
    this.keys = this.samples.flatMap((s, i) => (s.sync ? [i] : []));  // decode-order indices
    this.ready = new Map();   // frame index -> VideoFrame decoded ahead of use
    this.next = 0;            // decode-order index of the next sample to feed
    this.fedMax = -1;         // highest frame index fed since the last restart
    this.outMax = -1;         // highest frame index output since the last restart
    this.target = 0;          // frame currently requested
    this.flushed = false;     // decoder flushed at end of stream (needs a keyframe next)
    this.wake = null;         // resolves the pending wait for decoder output
    this.error = null;
    this.decoder = new VideoDecoder({
      output: (f) => this.onOutput(f),
      error: (e) => { this.error = e; this.wakeUp(); },
    });
    this.restart(0);
  }

  /** Decoded frame `index` (caller owns it and must close() it), or null if unavailable. */
  async frame(index) {
    this.target = index;
    if (this.ready.has(index)) return this.take(index);
    const k = this.keyBefore(index);
    // Restart if the frame has already been output (outputs come in presentation
    // order, so it is gone), or if a keyframe lies beyond what remains to be fed.
    if (this.error || this.flushed || index <= this.outMax || k > this.next) this.restart(k);
    while (!this.ready.has(index) && !this.error) {
      if (this.next < this.samples.length) {
        this.feed();
        if (this.decoder.decodeQueueSize >= MAX_QUEUE || this.fedMax >= index) await this.waitOutput();
      } else if (!this.flushed) {
        await this.decoder.flush().catch((e) => { this.error = e; });   // emit the last frames
        this.flushed = true;
      } else {
        break;
      }
    }
    return this.ready.has(index) ? this.take(index) : null;
  }

  close() {
    this.dropReady(() => true);
    if (this.decoder.state !== 'closed') this.decoder.close();
  }

  // ---- internals

  /** Decode-order index of the last keyframe whose frame is <= index. */
  keyBefore(index) {
    let best = this.keys[0];
    for (const k of this.keys) if (this.samples[k].frame <= index) best = k;
    return best;
  }

  restart(sampleIndex) {
    if (this.decoder.state === 'configured') this.decoder.reset();
    if (this.decoder.state !== 'closed') this.decoder.configure(this.config);
    this.dropReady(() => true);
    this.error = null;
    this.next = sampleIndex;
    this.fedMax = -1;
    this.outMax = -1;
    this.flushed = false;
  }

  feed() {
    const s = this.samples[this.next++];
    this.decoder.decode(new EncodedVideoChunk({
      type: s.sync ? 'key' : 'delta',
      timestamp: s.frame,            // frame index, so outputs map straight back
      data: this.bytes.subarray(s.offset, s.offset + s.size),
    }));
    this.fedMax = Math.max(this.fedMax, s.frame);
  }

  onOutput(frame) {
    const i = frame.timestamp;
    this.outMax = Math.max(this.outMax, i);
    // keep the requested frame and a window ahead of it; earlier ones are not needed
    if (i < this.target || i > this.target + LOOKAHEAD) {
      frame.close();
    } else {
      this.ready.get(i)?.close();
      this.ready.set(i, frame);
    }
    this.wakeUp();
  }

  take(index) {
    const f = this.ready.get(index);
    this.ready.delete(index);
    this.dropReady((k) => k < index);   // frames behind the request are no longer needed
    return f;
  }

  dropReady(pred) {
    for (const [k, f] of this.ready) if (pred(k)) { f.close(); this.ready.delete(k); }
  }

  /** Wait until the decoder outputs a frame (or 50 ms, so feeding can continue). */
  waitOutput() {
    return new Promise((resolve) => {
      this.wake = resolve;
      setTimeout(() => this.wakeUp(), 50);
    });
  }

  wakeUp() {
    const w = this.wake;
    this.wake = null;
    if (w) w();
  }
}
