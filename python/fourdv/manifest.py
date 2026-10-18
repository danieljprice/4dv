"""4DV manifest: dataclasses, JSON (de)serialisation and validation.

Pure Python (no third-party imports) so it can be reused anywhere.
"""
import json
import math
from dataclasses import dataclass, field, asdict
from typing import List, Optional

FORMAT = "4dv"
VERSION = "0.1"
MIMETYPE = "application/x-4dv"
SCALES = ("linear", "log")
INTERPOLATIONS = ("linear", "nearest")
BLEND_SPACES = ("display", "linear")
ENCODINGS = ("full",)
BASELINE_CODEC = "avc1"    # every reader supports it (spec 4.1); other codecs are allowed
AUDIO_CODECS = ("mp4a",)


@dataclass
class TimeAxis:
    frame_rate: float
    frame_count: int
    label: str = "time"
    units: str = "s"
    values: Optional[List[float]] = None


@dataclass
class ParameterAxis:
    name: str
    units: str = ""
    scale: str = "linear"
    interpolation: str = "linear"
    blend_space: str = "display"


@dataclass
class VideoInfo:
    width: int
    height: int
    codec: str = "avc1"
    pix_fmt: str = "yuv420p"
    color: str = "bt709"


@dataclass
class Stream:
    path: str
    value: float
    encoding: str = "full"


@dataclass
class Manifest:
    time: TimeAxis
    parameter: ParameterAxis
    video: VideoInfo
    streams: List[Stream]
    metadata: dict = field(default_factory=dict)
    poster: Optional[dict] = None   # {"frame": int, "value": float}; see spec 3.6
    audio: Optional[dict] = None    # {"path": str, "codec": "mp4a"}; see spec 3.7
    format: str = FORMAT
    version: str = VERSION

    def to_dict(self):
        """Return the manifest as a plain dict, keys in spec order."""
        d = asdict(self)
        order = ("format", "version", "time", "parameter", "video", "streams", "audio", "poster",
                 "metadata")
        return {k: d[k] for k in order if not (k in ("poster", "audio") and d[k] is None)}

    def to_json(self):
        return json.dumps(self.to_dict(), indent=2, ensure_ascii=False)

    @classmethod
    def from_dict(cls, d):
        """Build a Manifest from a dict, ignoring unknown keys (forward compatibility)."""
        def pick(klass, sub):
            names = klass.__dataclass_fields__
            return klass(**{k: v for k, v in sub.items() if k in names})
        return cls(
            time=pick(TimeAxis, d["time"]),
            parameter=pick(ParameterAxis, d["parameter"]),
            video=pick(VideoInfo, d["video"]),
            streams=[pick(Stream, s) for s in d["streams"]],
            metadata=d.get("metadata", {}) or {},
            poster=d.get("poster"),
            audio=d.get("audio"),
            format=d.get("format", ""),
            version=d.get("version", ""),
        )

    @classmethod
    def from_json(cls, text):
        return cls.from_dict(json.loads(text))

    def validate(self):
        """Return a list of human-readable problems (empty if the manifest is valid)."""
        errs = []
        if self.format != FORMAT:
            errs.append(f"format must be '{FORMAT}', got '{self.format}'")
        if self.version.split(".")[0] != VERSION.split(".")[0]:
            errs.append(f"unsupported major version '{self.version}'")
        t, p, v = self.time, self.parameter, self.video
        if not t.frame_rate > 0:
            errs.append("time.frame_rate must be > 0")
        if not (isinstance(t.frame_count, int) and t.frame_count >= 1):
            errs.append("time.frame_count must be an integer >= 1")
        if t.values is not None and len(t.values) != t.frame_count:
            errs.append("time.values must have frame_count entries")
        errs += _check_choice("parameter.scale", p.scale, SCALES)
        errs += _check_choice("parameter.interpolation", p.interpolation, INTERPOLATIONS)
        errs += _check_choice("parameter.blend_space", p.blend_space, BLEND_SPACES)
        if not (isinstance(v.codec, str) and len(v.codec) == 4 and v.codec.isalnum()):
            errs.append(f"video.codec must be a four-character sample entry code, got '{v.codec}'")
        if not (v.width > 0 and v.height > 0):
            errs.append("video.width and video.height must be > 0")
        if not self.streams:
            errs.append("at least one stream is required")
        values = [s.value for s in self.streams]
        if any(b <= a for a, b in zip(values, values[1:])):
            errs.append("stream values must be strictly increasing")
        if p.scale == "log" and any(x <= 0 for x in values):
            errs.append("log scale requires all stream values > 0")
        for s in self.streams:
            errs += _check_choice(f"encoding of {s.path}", s.encoding, ENCODINGS)
        if len({s.path for s in self.streams}) != len(self.streams):
            errs.append("stream paths must be unique")
        errs += self._poster_errors(values)
        if self.audio is not None:
            errs += _check_choice("audio.codec", self.audio.get("codec"), AUDIO_CODECS)
            if not self.audio.get("path"):
                errs.append("audio.path is required")
            elif self.audio["path"] in {s.path for s in self.streams}:
                errs.append("audio.path must differ from the stream paths")
        return errs

    def _poster_errors(self, values):
        """Check the optional poster frame against the time and parameter ranges."""
        if self.poster is None:
            return []
        f, v = self.poster.get("frame"), self.poster.get("value")
        errs = []
        if not (isinstance(f, int) and 0 <= f < self.time.frame_count):
            errs.append(f"poster.frame must be an integer in [0, {self.time.frame_count})")
        if not isinstance(v, (int, float)) or (values and not values[0] <= v <= values[-1]):
            errs.append("poster.value must lie within the stream values")
        return errs


def _check_choice(what, value, allowed):
    return [] if value in allowed else [f"{what} must be one of {allowed}, got '{value}'"]


def param_values(lo, hi, n, scale="linear"):
    """Return n values from lo to hi, evenly spaced in linear or log space."""
    if n == 1:
        return [float(lo)]
    if scale == "log":
        a, b = math.log10(lo), math.log10(hi)
        return [10 ** (a + (b - a) * i / (n - 1)) for i in range(n)]
    return [lo + (hi - lo) * i / (n - 1) for i in range(n)]
