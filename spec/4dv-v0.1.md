# 4DV File Format — v0.1 (draft)

Status: **experimental draft**. v0.x versions may introduce breaking changes.

## 1. Overview

A 4DV file holds video that varies along two axes:

- **time** — played back like normal video, at a fixed frame rate;
- **parameter** — a physical quantity (wavelength, grain size, echo time, …)
  sampled at N *keyframe values*, which the viewer scrubs independently of time.

Each parameter keyframe is stored as an ordinary, frame-synchronised video
stream. A player displays the two streams that bracket the current parameter
value and blends their frames in real time, so time and parameter can both be
changed during playback.

The file extension is `.4dv` and the media type is `application/x-4dv`.

## 2. Container

A 4DV file is a ZIP archive (PKWARE APPNOTE 6.3) with these constraints:

1. Every entry MUST use compression method 0 (STORED). Entries MUST NOT be
   encrypted. Video streams are already compressed; storing them uncompressed
   in the ZIP lets readers memory-map or HTTP range-read them in place.
2. The first entry MUST be named `mimetype`, MUST contain exactly the ASCII
   bytes `application/x-4dv` (no newline) and MUST have no extra field. The
   file can therefore be identified by the bytes at offset 30
   (`mimetypeapplication/x-4dv`).
3. The second entry MUST be `manifest.json` (UTF-8 JSON, §3).
4. Stream entries SHOULD live under `streams/`. The data of each stream entry
   MUST start at a file offset that is a multiple of 64 bytes. Writers achieve
   this by padding the local-header extra field (header ID `0x4456`, "4D").
5. ZIP64 extensions MAY be used for archives or entries larger than 4 GiB.
6. Readers MUST ignore entries not referenced by the manifest.

## 3. Manifest

`manifest.json` is a JSON object. Unknown keys MUST be ignored by readers.
A machine-readable JSON Schema is in [`manifest.schema.json`](manifest.schema.json).

```json
{
  "format": "4dv",
  "version": "0.1",
  "time": {
    "frame_rate": 10,
    "frame_count": 160,
    "label": "time",
    "units": "s",
    "values": null
  },
  "parameter": {
    "name": "grain size",
    "units": "µm",
    "scale": "log",
    "interpolation": "linear",
    "blend_space": "display"
  },
  "video": {
    "width": 1280,
    "height": 720,
    "codec": "avc1",
    "pix_fmt": "yuv420p",
    "color": "bt709"
  },
  "streams": [
    {"path": "streams/000.mp4", "value": 1.37, "encoding": "full"},
    {"path": "streams/001.mp4", "value": 2.57, "encoding": "full"}
  ],
  "metadata": {
    "title": "", "author": "", "created": "", "description": "", "source": ""
  }
}
```

### 3.1 Top level

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `format` | string | yes | Always `"4dv"`. |
| `version` | string | yes | `"MAJOR.MINOR"`. This document defines `0.1`. |
| `time` | object | yes | §3.2 |
| `parameter` | object | yes | §3.3 |
| `video` | object | yes | §3.4 |
| `streams` | array | yes | §3.5, at least one entry. |
| `poster` | object | no | §3.6 |
| `audio` | object | no | §3.7 |
| `metadata` | object | no | Free-form descriptive strings. |

### 3.2 `time`

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `frame_rate` | number > 0 | yes | Playback rate in frames per second. |
| `frame_count` | integer ≥ 1 | yes | Number of frames in every stream. |
| `label` | string | no | Axis label for display (default `"time"`). |
| `units` | string | no | Units of `values` (default `"s"`). |
| `values` | array of numbers, or null | no | Physical time of each frame (length `frame_count`), for display only, e.g. simulation time. When absent, frame *i* is labelled *i* / `frame_rate` seconds. |

### 3.3 `parameter`

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `name` | string | yes | Name of the parameter, e.g. `"wavelength"`. |
| `units` | string | no | Units of the stream values. |
| `scale` | `"linear"` \| `"log"` | yes | Space in which the slider moves and in which interpolation weights are computed. `log` requires all values > 0. |
| `interpolation` | `"linear"` \| `"nearest"` | no | Default `"linear"`. |
| `blend_space` | `"display"` \| `"linear"` | no | Default `"display"`: blend the decoded (gamma-encoded) RGB values. `"linear"`: convert to linear light, blend, convert back. |

### 3.4 `video`

Describes properties shared by all streams.

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `width`, `height` | integer | yes | Frame size in pixels. |
| `codec` | string | yes | ISO-BMFF sample entry code of the streams, e.g. `avc1` (H.264), `av01` (AV1) or `hvc1` (HEVC); see §4.1. |
| `pix_fmt` | string | no | e.g. `yuv420p`. |
| `color` | string | no | Colour primaries / matrix, e.g. `bt709`. |

### 3.5 `streams`

An array, ordered by strictly increasing `value`.

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `path` | string | yes | ZIP entry name of the stream. |
| `value` | number | yes | Parameter value of this keyframe. |
| `encoding` | string | yes | `"full"`: a self-contained video. |

Other encodings may be defined by future versions. Readers MUST reject files
that contain an encoding they do not implement.

### 3.6 `poster`

The frame shown when a still image of the file is needed (file-browser
thumbnails, the player before playback starts), analogous to a QuickTime poster
frame.

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `frame` | integer | yes | Time index, 0 ≤ `frame` < `time.frame_count`. |
| `value` | number | yes | Parameter value, within the range of the stream values; blended as in §5 when between streams. |

When `poster` is absent, readers use the middle frame (`frame_count` / 2,
rounded down) of the middle stream (index N / 2, rounded down).

### 3.7 `audio`

An optional sound track shared by all streams (it does not vary with the parameter).

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `path` | string | yes | ZIP entry name, e.g. `audio.m4a`. Stored and 64-byte aligned like the streams. |
| `codec` | string | yes | `mp4a`: an MP4 file with one AAC-LC audio track. |

Audio time 0 corresponds to frame 0. Players SHOULD play the audio during
normal-speed playback, keeping the video in sync with it, and SHOULD silence it
while paused, scrubbing or scanning at other speeds. AAC decoders ship with every
major operating system and browser, so, like H.264, it needs no licensing by players.

## 4. Stream requirements

Every stream MUST:

- be an MP4 (ISO-BMFF) file with exactly one video track using `video.codec`;
- have dimensions `video.width` × `video.height`;
- be constant frame rate at `time.frame_rate`, with exactly `time.frame_count`
  frames, where frame *i* has presentation time *i* / `frame_rate`.

Frame *i* of every stream depicts the same instant of time. Streams SHOULD
have a keyframe interval of at most one second so that seeking in time is
fast, and SHOULD place the `moov` box before `mdat` ("faststart").

### 4.1 Codecs

The container is codec-agnostic: a stream may use any video codec that MP4
(ISO-BMFF) can carry, named by its sample entry code in `video.codec`. To keep
files playable on every platform without licensing agreements, the format
defines a baseline:

- `avc1` (H.264, 8-bit 4:2:0) is the baseline codec. Every reader MUST support
  it. H.264 decoders are part of every major operating system and browser. A
  file whose streams all use `avc1` is a *baseline file*; writers SHOULD produce
  baseline files for anything meant to be shared.
- `av01` (AV1, 8-bit 4:2:0) is royalty-free and gives files about 20% smaller
  at equal quality. Readers SHOULD support it. Not every platform can play AV1
  yet (for example, Safari 27 offers no AV1 through WebCodecs).
- HEVC (`hvc1` or `hev1`) and other codecs MAY be used, but writers SHOULD NOT
  use HEVC for files meant to be shared: decoding it can require patent
  licences, and it is not available everywhere (for example in all browsers on
  Linux, or on Windows without a paid extension). It is reasonable where every
  intended reader has a decoder, for example on Apple devices, where it gives
  files about 20% smaller than H.264 and can avoid re-encoding camera footage.
- A reader that cannot decode a file's codec MUST say which codec is missing
  rather than fail silently.

## 5. Playback semantics

Let the stream values be v₀ < v₁ < … < v₍N−1₎ and the requested parameter value
be *v*, clamped to [v₀, v₍N−1₎]. Define the map *s* as the identity for
`scale: "linear"` and log₁₀ for `scale: "log"`, and *u* = *s*(*v*),
*uₖ* = *s*(*vₖ*).

- Find *k* with *uₖ* ≤ *u* ≤ *uₖ₊₁* and set *t* = (*u* − *uₖ*) / (*uₖ₊₁* − *uₖ*).
- `interpolation: "linear"`: output = (1 − *t*) · frameₖ + *t* · frameₖ₊₁,
  evaluated per pixel in the colour space given by `blend_space`.
- `interpolation: "nearest"`: output = frameₖ if *t* < 0.5, else frameₖ₊₁.
- With a single stream, output = frame₀.

A player's parameter slider SHOULD move uniformly in *u* (i.e. logarithmically
for `scale: "log"`).

## 6. Versioning

- `0.x` — experimental; any change may break compatibility.
- `1.0` — stable.
- `1.x` — backwards-compatible additions only.
- `2.0` — breaking changes, only with strong justification.

Readers MUST reject files whose major version they do not support, and SHOULD
open files with a newer minor version of a supported major version, ignoring
unknown keys.

## 7. Conformance checklist

A file conforms to v0.1 when:

1. it is a ZIP archive whose entries are all STORED and unencrypted;
2. the first entry is `mimetype` with content `application/x-4dv` and no extra field;
3. the second entry is `manifest.json` and it validates against §3;
4. stream values are strictly increasing (and > 0 when `scale` is `log`);
5. every stream path exists, its data starts on a 64-byte boundary, and the
   stream satisfies §4;
6. if `audio` is present, its entry exists, starts on a 64-byte boundary and
   holds an audio track of the declared codec.

The reference tool `python3 -m fourdv validate FILE` checks all of these.
