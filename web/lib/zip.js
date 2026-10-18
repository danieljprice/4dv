// Minimal ZIP central-directory reader: enough to locate STORED entries
// (including ZIP64) so their bytes can be read in place.

const u16 = (v, i) => v.getUint16(i, true);
const u32 = (v, i) => v.getUint32(i, true);
const u64 = (v, i) => Number(v.getBigUint64(i, true));
const view = (b) => new DataView(b.buffer, b.byteOffset, b.byteLength);

/**
 * Index the entries of a ZIP archive.
 * @param source object with `size` and async `read(offset, length)` -> Uint8Array
 * @returns Map name -> {method, size, dataOffset}
 */
export async function zipEntries(source) {
  // End of central directory record: search backwards (a comment may follow it).
  const tailLen = Math.min(source.size, 22 + 0xffff + 20);
  const tailStart = source.size - tailLen;
  const tail = view(await source.read(tailStart, tailLen));
  let eocd = -1;
  for (let i = tailLen - 22; i >= 0; i--) {
    if (u32(tail, i) === 0x06054b50) { eocd = i; break; }
  }
  if (eocd < 0) throw new Error('not a ZIP archive');
  let count = u16(tail, eocd + 10);
  let cdSize = u32(tail, eocd + 12);
  let cdOffset = u32(tail, eocd + 16);
  // ZIP64 end of central directory locator sits just before the EOCD.
  if (eocd >= 20 && u32(tail, eocd - 20) === 0x07064b50) {
    const z = view(await source.read(u64(tail, eocd - 20 + 8), 56));
    if (u32(z, 0) !== 0x06064b50) throw new Error('corrupt ZIP64 end of central directory');
    count = u64(z, 32);
    cdSize = u64(z, 40);
    cdOffset = u64(z, 48);
  }

  const cd = await source.read(cdOffset, cdSize);
  const v = view(cd);
  const entries = new Map();
  let p = 0;
  for (let n = 0; n < count; n++) {
    if (u32(v, p) !== 0x02014b50) throw new Error('corrupt ZIP central directory');
    const method = u16(v, p + 10);
    let csize = u32(v, p + 20), usize = u32(v, p + 24);
    const nameLen = u16(v, p + 28), extraLen = u16(v, p + 30), commentLen = u16(v, p + 32);
    let offset = u32(v, p + 42);
    const name = new TextDecoder().decode(cd.subarray(p + 46, p + 46 + nameLen));
    // ZIP64 extended information (header 0x0001) replaces 0xFFFFFFFF fields, in order.
    for (let e = p + 46 + nameLen; e + 4 <= p + 46 + nameLen + extraLen;) {
      const id = u16(v, e), len = u16(v, e + 2);
      if (id === 0x0001) {
        let q = e + 4;
        if (usize === 0xffffffff) { usize = u64(v, q); q += 8; }
        if (csize === 0xffffffff) { csize = u64(v, q); q += 8; }
        if (offset === 0xffffffff) offset = u64(v, q);
      }
      e += 4 + len;
    }
    entries.set(name, { method, size: usize, compressedSize: csize, headerOffset: offset });
    p += 46 + nameLen + extraLen + commentLen;
  }
  // Data starts after the local header, whose extra field may differ from the central one.
  await Promise.all([...entries.values()].map(async (e) => {
    const h = view(await source.read(e.headerOffset, 30));
    if (u32(h, 0) !== 0x04034b50) throw new Error('corrupt ZIP local header');
    e.dataOffset = e.headerOffset + 30 + u16(h, 26) + u16(h, 28);
  }));
  return entries;
}
