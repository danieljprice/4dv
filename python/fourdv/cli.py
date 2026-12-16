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


def cmd_gaia(a):
    from .gaia.demo import build
    build(a.output, a.param, a.view, a.span, a.frames, a.fps, a.gmax, release=a.release,
          workers=a.workers, crf=a.crf, credit=a.credit, from_now=a.from_now)
    print(f"wrote {a.output}")


def cmd_stamp(a):
    from .stamp import stamp
    for f in a.files:
        stamp(f, text=a.text, corner=a.corner)
        print(f"stamped {f}")


def cmd_present(a):
    from .serve import present
    try:
        present(a.files, a.port, a.open)
    except (OSError, ValueError) as e:
        sys.exit(str(e))


def cmd_poster(a):
    from .poster import poster
    value, frame = poster(a.file, a.output, a.p, a.t)
    print(f"wrote {a.output} (frame {frame}, parameter {value:g})")


def cmd_export(a):
    from .export import export
    frames, fps = export(a.file, a.output, a.p, a.plays, not a.no_slider, a.crf)
    print(f"wrote {a.output} ({frames} frames, {frames / fps:.1f} s)")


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

    p = sub.add_parser("gaia", help="render the Gaia sky: time plays stellar motions, the slider "
                                    "scrubs wavelength, distance or metallicity")
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--param", default="wavelength",
                   help="slider: wavelength, distance, metallicity or angle (taurus-swing) for the "
                        "star-field views; the films in gaia/films each name their own")
    p.add_argument("--view", default="sky",
                   help="whole sky (sky); the Orion or Taurus field; 3D views of the stars within "
                        "100 or 500 pc (cube, sphere500, orion-fly); Orion from stars within 500 pc "
                        "(orion-sky500); face-on maps from above the plane (top100, top500); the "
                        "Taurus extinction map with stars (taurus-dust, taurus-members, taurus-zoom-*, "
                        "taurus-swing); or any view defined in gaia/films")
    p.add_argument("--release", default="dr3", choices=("dr3", "dr4"), help="Gaia data release")
    p.add_argument("--span", type=float, default=1e5, help="years either side of today")
    p.add_argument("--from-now", action="store_true",
                   help="play from today to +span instead of -span to +span (straight-line motion)")
    p.add_argument("--frames", type=int, default=451)
    p.add_argument("--fps", type=float, default=30)
    p.add_argument("--gmax", type=float, default=12.0,
                   help="faintest G magnitude drawn as individual stars")
    p.add_argument("--workers", type=int, help="render processes (default 3; each needs ~1 GB)")
    p.add_argument("--crf", type=int, default=24,
                   help="H.264 quality (dense star fields are costly: 28 is ~40%% the size of 20)")
    p.add_argument("--credit", default="© Daniel Price 2026",
                   help="text burned into the bottom-left corner ('' for none)")
    p.set_defaults(func=cmd_gaia)

    p = sub.add_parser("stamp", help="burn a credit line into every stream of existing .4dv files")
    p.add_argument("files", nargs="+")
    p.add_argument("--text", default="© Daniel Price 2026")
    p.add_argument("--corner", choices=("bl", "br", "tl", "tr"), default="bl")
    p.set_defaults(func=cmd_stamp)

    p = sub.add_parser("present", help="serve .4dv files to the web player for linking from slides")
    p.add_argument("files", nargs="+")
    p.add_argument("--port", type=int, default=8000)
    p.add_argument("--open", action="store_true", help="open each link in the default browser")
    p.set_defaults(func=cmd_present)

    p = sub.add_parser("poster", help="save one frame of a .4dv as a PNG (e.g. a slide image)")
    p.add_argument("file")
    p.add_argument("-o", "--output", required=True, help="PNG file to write")
    p.add_argument("--p", type=float, help="parameter value (nearest stream; default: middle stream)")
    p.add_argument("--t", type=float, default=0.0, help="time in seconds")
    p.set_defaults(func=cmd_poster)

    p = sub.add_parser("export", help="flatten a .4dv into a plain MP4 (for chat apps, slides, "
                                      "the web): the slider sweeps its range, or holds one value")
    p.add_argument("file")
    p.add_argument("-o", "--output", required=True, help="MP4 file to write")
    p.add_argument("--p", type=float, help="hold the slider at this value (default: sweep it "
                                           "from the first stream to the last)")
    p.add_argument("--plays", type=int, default=1,
                   help="times the movie plays through during the export (slows the sweep)")
    p.add_argument("--no-slider", action="store_true", help="do not draw the slider in the picture")
    p.add_argument("--crf", type=int, default=18, help="H.264 quality (lower is better)")
    p.set_defaults(func=cmd_export)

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
