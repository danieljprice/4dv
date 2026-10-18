"""Read and write the 4DV ZIP container.

All entries are STORED (uncompressed). The 'mimetype' entry comes first, then
'manifest.json', then the streams, each padded so its data starts on a 64-byte
boundary (allowing in-place memory mapping / range reads).
"""
import os
import shutil
import struct
import zipfile

from .manifest import Manifest, MIMETYPE

ALIGN = 64
PAD_HEADER_ID = 0x4456      # "4D": extra-field ID used for alignment padding
LOCAL_HEADER_SIZE = 30
ZIP64_EXTRA_SIZE = 20       # zip64 extra that zipfile appends for very large entries
FIXED_TIMESTAMP = (1980, 1, 1, 0, 0, 0)


def _stored_info(name):
    """A ZipInfo for an uncompressed entry with a reproducible timestamp."""
    zi = zipfile.ZipInfo(name, date_time=FIXED_TIMESTAMP)
    zi.compress_type = zipfile.ZIP_STORED
    zi.external_attr = 0o644 << 16
    return zi


def _padding_extra(data_start_without_extra):
    """Extra-field bytes that move the entry data onto the next 64-byte boundary."""
    # Extra field record = 4-byte header + payload; payload may be empty.
    pad = (-(data_start_without_extra + 4)) % ALIGN
    return struct.pack("<HH", PAD_HEADER_ID, pad) + b"\0" * pad


def write_bundle(path, manifest, stream_files, audio_file=None):
    """Write a .4dv file.

    manifest     -- Manifest whose streams[i].path names the ZIP entry for stream i
    stream_files -- local MP4 file paths, one per manifest stream, same order
    audio_file   -- local MP4/M4A audio file, stored at manifest.audio["path"]
    """
    if (audio_file is None) != (manifest.audio is None):
        raise ValueError("give an audio file exactly when the manifest has audio")
    if len(stream_files) != len(manifest.streams):
        raise ValueError("need one stream file per manifest stream")
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED, allowZip64=True) as zf:
        zf.writestr(_stored_info("mimetype"), MIMETYPE)
        zf.writestr(_stored_info("manifest.json"), manifest.to_json().encode("utf-8"))
        for stream, src in zip(manifest.streams, stream_files):
            _write_aligned(zf, stream.path, src)
        if audio_file:
            _write_aligned(zf, manifest.audio["path"], audio_file)
    check_alignment(path)


def _write_aligned(zf, name, src):
    """Copy src into the archive as a STORED entry with 64-byte aligned data."""
    size = os.path.getsize(src)
    zi = _stored_info(name)
    zi.file_size = size
    zip64 = size * 1.05 > zipfile.ZIP64_LIMIT
    start = zf.fp.tell() + LOCAL_HEADER_SIZE + len(name.encode("utf-8"))
    zi.extra = _padding_extra(start + (ZIP64_EXTRA_SIZE if zip64 else 0))
    with open(src, "rb") as fin, zf.open(zi, "w", force_zip64=zip64) as fout:
        shutil.copyfileobj(fin, fout, 1 << 20)


def entry_offsets(path):
    """Return {name: (data_offset, size, compress_type)} for every entry."""
    out = {}
    with zipfile.ZipFile(path) as zf, open(path, "rb") as f:
        for zi in zf.infolist():
            f.seek(zi.header_offset)
            hdr = f.read(LOCAL_HEADER_SIZE)
            name_len, extra_len = struct.unpack("<HH", hdr[26:30])
            out[zi.filename] = (zi.header_offset + LOCAL_HEADER_SIZE + name_len + extra_len,
                                zi.file_size, zi.compress_type)
    return out


def check_alignment(path):
    """Raise if any stream (or audio) entry of the manifest is not 64-byte aligned."""
    manifest, offsets = read_bundle(path)
    for name in media_paths(manifest):
        off = offsets[name][0]
        if off % ALIGN:
            raise RuntimeError(f"{name} data at offset {off} is not {ALIGN}-byte aligned")


def media_paths(manifest):
    """ZIP entry names of the streams and the audio track (if any)."""
    return [s.path for s in manifest.streams] + ([manifest.audio["path"]] if manifest.audio else [])


def read_bundle(path):
    """Return (Manifest, entry_offsets) for a .4dv file."""
    with zipfile.ZipFile(path) as zf:
        manifest = Manifest.from_json(zf.read("manifest.json").decode("utf-8"))
    return manifest, entry_offsets(path)


def container_errors(path):
    """Return a list of container-level problems (spec section 2)."""
    errs = []
    try:
        zf = zipfile.ZipFile(path)
    except zipfile.BadZipFile as e:
        return [f"not a ZIP archive: {e}"]
    with zf:
        infos = zf.infolist()
        names = [zi.filename for zi in infos]
        if not names or names[0] != "mimetype":
            errs.append("first entry must be 'mimetype'")
        elif zf.read("mimetype") != MIMETYPE.encode("ascii"):
            errs.append(f"mimetype content must be '{MIMETYPE}'")
        elif infos[0].extra:
            errs.append("mimetype entry must have no extra field")
        if len(names) < 2 or names[1] != "manifest.json":
            errs.append("second entry must be 'manifest.json'")
        for zi in infos:
            if zi.compress_type != zipfile.ZIP_STORED:
                errs.append(f"{zi.filename} is compressed (must be STORED)")
            if zi.flag_bits & 0x1:
                errs.append(f"{zi.filename} is encrypted")
    return errs


def unpack(path, outdir):
    """Extract every entry of a .4dv into outdir."""
    with zipfile.ZipFile(path) as zf:
        zf.extractall(outdir)
