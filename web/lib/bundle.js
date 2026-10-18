// An opened .4dv file: manifest, parameter axis and access to each stream's bytes.
import { zipEntries } from './zip.js';
import { parseManifest } from './manifest.js';
import { ParameterAxis } from './axis.js';

export const MIMETYPE = 'application/x-4dv';

export class Bundle4DV {
  /** Open a .4dv from a byte source (see source.js). */
  static async open(source) {
    const entries = await zipEntries(source);
    const read = async (name) => {
      const e = entries.get(name);
      if (!e) throw new Error(`4DV file is missing '${name}'`);
      if (e.method !== 0) throw new Error(`'${name}' is compressed; 4DV entries must be stored`);
      return source.read(e.dataOffset, e.size);
    };
    const text = async (name) => new TextDecoder().decode(await read(name));
    if (entries.keys().next().value !== 'mimetype' || (await text('mimetype')) !== MIMETYPE) {
      throw new Error(`not a 4DV file: missing '${MIMETYPE}' mimetype entry`);
    }
    const manifest = parseManifest(await text('manifest.json'));
    return new Bundle4DV(manifest, read);
  }

  constructor(manifest, read) {
    this.manifest = manifest;
    this.axis = new ParameterAxis(manifest.streams.map((s) => s.value),
                                  manifest.parameter.scale, manifest.parameter.interpolation);
    this.read = read;
  }

  /** Bytes of stream i (an MP4 file). */
  streamBytes(i) { return this.read(this.manifest.streams[i].path); }

  /** Bytes of the audio track (an MP4/M4A file), or null if there is none. */
  audioBytes() { return this.manifest.audio ? this.read(this.manifest.audio.path) : null; }
}
