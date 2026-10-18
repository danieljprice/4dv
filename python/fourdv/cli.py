"""Command-line interface: python3 -m fourdv {pack,synth,info,validate,unpack}."""
import argparse
import sys

from .container import read_bundle, unpack
from .manifest import param_values


def cmd_pack(a):
    from .pack import pack
    if (a.values is None) == (a.range is None):
        sys.exit("give exactly one of --values or --range")
    values = a.values or param_values(a.range[0], a.range[1], len(a.inputs), a.scale)
    meta = {k: v for k, v in (("title", a.title), ("source", a.source),
                              ("author", a.author), ("description", a.description)) if v}
    poster = {"frame": int(a.poster[0]), "value": a.poster[1]} if a.poster else None
    pack(a.inputs, a.output, values, a.name, a.units, a.scale, a.interpolation,
         reencode_streams=a.reencode, codec=a.codec, keyint=a.keyint, crf=a.crf, metadata=meta, poster=poster)
    print(f"wrote {a.output}")


def cmd_synth(a):
    import tempfile
    from .synth import synth_array, synth_audio
    from .writer import write_4dv
    data = synth_array(a.frames, a.params, a.height, a.width)
    values = param_values(1.0, 100.0, a.params, "log")
    with tempfile.TemporaryDirectory() as tmp:
        audio = synth_audio(a.frames / a.fps, f"{tmp}/audio.m4a") if a.audio else None
        write_4dv(a.output, data, values, a.fps, "synthetic", "arb", "log", codec=a.codec,
                  audio=audio, metadata={"title": "4DV synthetic test pattern",
                                         "description": "F = frame index, P = stream index"})
    print(f"wrote {a.output}")


def cmd_multicam(a):
    from .multicam import multicam
    if len(a.values) != len(a.clips):
        sys.exit(f"{len(a.clips)} clips but {len(a.values)} values")
    w, h = (int(x) for x in a.size.lower().split("x"))
    meta = {k: v for k, v in (("title", a.title), ("source", a.source)) if v}
    multicam(a.clips, a.output, a.values, a.name, a.units, a.fps, (w, h),
             align_faces=a.align_faces, face_fraction=a.face_fraction, audio_from=a.audio_from,
             codec=a.codec, crf=a.crf, stabilise=not a.no_stabilise, metadata=meta)
    print(f"wrote {a.output}")


def cmd_info(a):
    m, offsets = read_bundle(a.file)
    t, p, v = m.time, m.parameter, m.video
    print(f"{a.file}: 4DV v{m.version}")
    print(f"  video     {v.width}x{v.height} {v.codec}, {t.frame_count} frames at {t.frame_rate} fps")
    print(f"  parameter {p.name} [{p.units}] scale={p.scale} interpolation={p.interpolation}")
    for s in m.streams:
        print(f"    {s.value:12.6g}  {s.path}  ({offsets[s.path][1] / 1e6:.1f} MB, {s.encoding})")
    if m.audio:
        print(f"  audio     {m.audio['path']} ({m.audio['codec']}, {offsets[m.audio['path']][1] / 1e6:.1f} MB)")
    for k, val in m.metadata.items():
        print(f"  {k}: {val}")


def cmd_validate(a):
    from .validate import validate
    bad = False
    for f in a.files:
        errs, warns = validate(f)
        print(f"{f}: {'INVALID' if errs else 'OK'}")
        for e in errs:
            print(f"  error: {e}")
        for w in warns:
            print(f"  warning: {w}")
        bad = bad or bool(errs)
    sys.exit(1 if bad else 0)


def cmd_unpack(a):
    unpack(a.file, a.outdir)
    print(f"extracted {a.file} to {a.outdir}")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="fourdv", description="Tools for the 4DV format")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("pack", help="bundle frame-synchronised MP4s into a .4dv")
    p.add_argument("inputs", nargs="+", help="MP4 files in order of increasing parameter")
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--name", required=True, help="parameter name")
    p.add_argument("--units", default="")
    p.add_argument("--scale", choices=("linear", "log"), default="linear")
    p.add_argument("--interpolation", choices=("linear", "nearest"), default="linear")
    p.add_argument("--values", type=float, nargs="+", help="parameter value per input")
    p.add_argument("--range", type=float, nargs=2, metavar=("LO", "HI"),
                   help="evenly spaced values (in --scale) from LO to HI")
    p.add_argument("--reencode", action="store_true", help="re-encode with a short GOP")
    p.add_argument("--keyint", type=int, default=10)
    p.add_argument("--codec", choices=("h264", "av1"), default="h264",
                   help="codec for --reencode (h264 plays everywhere; av1 is ~20%% smaller but not in Safari's web player)")
    p.add_argument("--crf", type=int, help="quality (default: 18 for h264, 10 for av1)")
    p.add_argument("--poster", type=float, nargs=2, metavar=("FRAME", "VALUE"),
                   help="frame index and parameter value used for thumbnails")
    for k in ("title", "source", "author", "description"):
        p.add_argument(f"--{k}")
    p.set_defaults(func=cmd_pack)

    p = sub.add_parser("synth", help="write a synthetic test-pattern .4dv")
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--frames", type=int, default=60)
    p.add_argument("--params", type=int, default=5)
    p.add_argument("--fps", type=float, default=10)
    p.add_argument("--width", type=int, default=640)
    p.add_argument("--height", type=int, default=360)
    p.add_argument("--codec", choices=("h264", "av1"), default="h264")
    p.add_argument("--audio", action="store_true", help="add a tone that beeps every second")
    p.set_defaults(func=cmd_synth)

    p = sub.add_parser("multicam", help="sync, normalise and pack clips from several cameras")
    p.add_argument("clips", nargs="+", help="clips of the same scene, in parameter order")
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--values", type=float, nargs="+", required=True,
                   help="parameter value of each clip, e.g. camera angles")
    p.add_argument("--name", default="camera angle")
    p.add_argument("--units", default="°")
    p.add_argument("--fps", type=float, default=30)
    p.add_argument("--size", default="1080x1920", help="output WIDTHxHEIGHT")
    p.add_argument("--no-stabilise", action="store_true",
                   help="keep handheld camera motion (default: steady each clip)")
    p.add_argument("--align-faces", action="store_true",
                   help="crop each frame so the face is framed alike in every clip (macOS)")
    p.add_argument("--face-fraction", type=float, default=0.12,
                   help="face height as a fraction of the frame with --align-faces")
    p.add_argument("--audio-from", help="clip to take the sound from (default: loudest)")
    p.add_argument("--codec", choices=("h264", "av1"), default="h264")
    p.add_argument("--crf", type=int, help="quality (default: 23 for h264, 20 for av1)")
    p.add_argument("--title")
    p.add_argument("--source")
    p.set_defaults(func=cmd_multicam)

    p = sub.add_parser("info", help="summarise a .4dv")
    p.add_argument("file")
    p.set_defaults(func=cmd_info)

    p = sub.add_parser("validate", help="check .4dv files against the spec")
    p.add_argument("files", nargs="+")
    p.set_defaults(func=cmd_validate)

    p = sub.add_parser("unpack", help="extract a .4dv")
    p.add_argument("file")
    p.add_argument("outdir")
    p.set_defaults(func=cmd_unpack)

    a = ap.parse_args(argv)
    a.func(a)
