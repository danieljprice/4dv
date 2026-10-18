// Random-access byte sources for .4dv files: a local File/Blob, an in-memory
// buffer, or a URL read with HTTP range requests (falling back to one full
// download when the server ignores ranges).

/** Bytes held in memory. */
export class BufferSource {
  constructor(bytes) {
    this.bytes = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    this.size = this.bytes.length;
  }
  async read(offset, length) {
    return this.bytes.subarray(offset, offset + length);
  }
}

/** A File or Blob (e.g. from drag and drop or a file input). */
export class BlobSource {
  constructor(blob) {
    this.blob = blob;
    this.size = blob.size;
  }
  async read(offset, length) {
    return new Uint8Array(await this.blob.slice(offset, offset + length).arrayBuffer());
  }
}

/** A URL on a server that honours Range requests. */
export class RangeSource {
  constructor(url, size) {
    this.url = url;
    this.size = size;
  }
  async read(offset, length) {
    const r = await fetch(this.url, { headers: { Range: `bytes=${offset}-${offset + length - 1}` } });
    if (r.status !== 206) throw new Error(`range request failed (${r.status}) for ${this.url}`);
    return new Uint8Array(await r.arrayBuffer());
  }
}

/** Open a URL: range requests if supported, else download the whole file. */
export async function openURL(url) {
  const r = await fetch(url, { headers: { Range: 'bytes=0-0' } });
  if (!r.ok) throw new Error(`cannot fetch ${url} (${r.status})`);
  const total = r.headers.get('Content-Range')?.match(/\/(\d+)$/);
  if (r.status === 206 && total) {
    await r.arrayBuffer();  // discard the probe byte
    return new RangeSource(url, Number(total[1]));
  }
  return new BufferSource(await r.arrayBuffer());
}
