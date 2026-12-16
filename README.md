# 4DV — A four dimensional video format

A 4DV file (`.4dv`) holds video with two axes: **time**, which plays like
normal video, and a **physical parameter** (wavelength, grain size, echo time,
…) that the viewer scrubs with a slider while it plays. Currently each sampled 
parameter value is an ordinary frame-synchronised MP4 stream; the player blends
the two streams that bracket the slider value on the GPU.

| Directory | Contents |
| --- | --- |
| [spec/](spec/) | Format specification v0.1 (draft) and manifest JSON Schema |
| [python/](python/) | `fourdv` package: pack MP4s, write from numpy, validate, inspect |
| [player/](player/) | Native macOS player (Swift, AVFoundation + Metal) |
| [web/](web/) | Web player (WebCodecs + WebGL2, no build step or dependencies) |
| `examples/` | Generated example files (not tracked) |

## Python tools

Requires Python ≥ 3.9, numpy and ffmpeg on the `PATH`.

```bash
export PYTHONPATH=python          # or: pip install -e python

# bundle frame-synchronised MP4s (in order of increasing parameter value)
python3 -m fourdv pack movie*.mp4 --name "grain size" --units "µm" --scale log \
    --values 1.37 2.57 4.81 --reencode -o out.4dv

python3 -m fourdv synth -o examples/synth.4dv   # test pattern
python3 -m fourdv validate out.4dv
python3 -m fourdv info out.4dv
```

`--reencode` re-encodes with a keyframe every 10 frames, which keeps seeking in
time fast. The default codec is H.264, which plays everywhere; `--codec av1` gives
files about 20% smaller at equal quality and is royalty-free, but needs an AV1
decoder: the web player cannot play AV1 in Safari (its WebCodecs lacks AV1), and
the macOS player needs an M3-or-later Mac. Use H.264 for files shared on the web. See
[experiments/RESULTS.md](experiments/RESULTS.md). From numpy:

```python
from fourdv import write_4dv
write_4dv("out.4dv", data, param_values, fps=10, name="wavelength", units="nm",
          scale="linear", cmap="inferno")     # data shape (time, parameter, y, x)
```

### Several cameras filming one scene

`fourdv multicam` turns clips of the same scene from different cameras (e.g.
phones at different angles) into one 4DV whose parameter is the camera:

```bash
python3 -m fourdv multicam left.mov centre.mov right.mov --values -45 0 45 -o scene.4dv
```

It synchronises the clips by their sound (to within a few milliseconds), trims them
to the time all of them cover, converts HDR iPhone footage to SDR, turns portrait
clips upright, resamples them to a common frame rate and size (`--fps`, `--size`,
default 30 fps at 1080x1920), and adds the sound of the clearest microphone as the
file's audio track. Handheld clips are steadied: held completely still when that
crops little, otherwise just freed of shake (`--no-stabilise` keeps the original
motion). `--align-faces` (macOS: Apple Vision, plus Pillow) also crops every frame
so the face is the same size and position in every angle.

Tests: `python3 -m unittest discover python/tests`

## macOS player

Requires macOS 14+ and Xcode (the scripts set `DEVELOPER_DIR` to
`/Applications/Xcode.app` automatically if `xcode-select` points elsewhere).

```bash
cd player
scripts/make_app.sh --install      # builds 4DV Player into ~/Applications, registers .4dv
swift run FourDVPlayer ../examples/synth.4dv   # or run straight from the package
```

Controls follow QuickTime Player: space plays/pauses; ⏪ ⏩ (or J / L) scan
backwards/forwards, faster with each press (2×–60×), K pauses; ← → step one
frame, ⌥← ⌥→ jump to the start/end; drag the timeline to scrub. ↑ ↓ step one
parameter stream. Drag-and-drop or ⌘O opens a file. Set `FOURDV_TIMING=1` to log decode
times, `FOURDV_DEBUG=1` to log view set-up and draws (`=2` also reads back a pixel
of each drawn frame). For the installed app: `open --env FOURDV_DEBUG=1 --stderr log.txt file.4dv`.

The app bundles two Quick Look extensions, registered by `make_app.sh --install`:
Finder thumbnails (the manifest's `poster` frame, or the middle frame of the middle
stream) and an interactive, autoplaying preview for the space bar and Finder's
preview pane. If Finder does not pick them up, check
`pluginkit -m -A -v -i org.open4dv.player.preview` (and `.thumbnail`), enable
them under System Settings ▸ General ▸ Login Items & Extensions ▸ Quick Look, and
run `qlmanage -r cache`. `qlmanage -x -t -o /tmp file.4dv` renders a thumbnail.

Tests: `swift test` (needs Xcode's toolchain, e.g.
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`).
`FOURDV_BENCH=path/to/file.4dv swift test --filter Benchmark` reports decode timing.

## Web player

The web player needs a browser with WebCodecs and WebGL2 (current Chrome, Edge, Firefox and Safari).
You can launch a local static web server for testing as follows:

```bash
python3 web/serve.py                 # then open one of:
# http://localhost:8000/web/                                  (open or drop a file)
# http://localhost:8000/web/?src=/examples/pds70-grainsize.4dv
```

Controls and keyboard shortcuts are as in the macOS player. You can also give URL parameters:

| parameter   | meaning                                                                  |
|-------------|--------------------------------------------------------------------------|
| `src=URL`   | file to open (read with Range requests when the server supports them)    |
| `present=1` | presentation mode: black page, no welcome screen, controls and cursor shown only while the mouse moves |
| `p=VALUE`   | starting slider value, in the parameter's own units                      |
| `t=SECONDS` | starting time                                                            |
| `autoplay=1`| start playing once open                                                  |
| `loop=0\|1` | loop playback (default 1)                                                |

Besides the usual keys, F toggles full screen, PageDown/PageUp (what presentation
clickers send) step the slider one stream up/down, and Home returns to the starting `p`/`t`.

### Using 4DV in a talk

```bash
fourdv present taurus.4dv pds70.4dv     # prints one link per file; --open, --port 8000
fourdv poster taurus.4dv -o taurus.png --p 450 --t 2   # a still for the slide
```

For places that only play ordinary video (Slack, email, a slide with no network),
flatten the file to a plain MP4. The slider sweeps from the first stream to the last
while time plays, with the slider drawn into the picture:

```bash
fourdv export taurus.4dv -o taurus.mp4             # sweep the slider once
fourdv export taurus.4dv -o taurus.mp4 --plays 4   # slower sweep: the movie plays 4 times
fourdv export taurus.4dv -o taurus.mp4 --p 450     # hold the slider at one value
```

`fourdv present` serves the web player and the named files (from anywhere on disk)
until Ctrl-C, printing links such as
`http://localhost:8000/web/?present=1&src=/files/taurus.4dv`. In Google Slides or
Keynote, add the link to some text or to the poster image (add `&p=…&t=…` to open at a
particular slider value and time). Clicking it during the show opens the movie in the
browser: press F for full screen, use PageUp/PageDown on the clicker to move the
slider, and Cmd+W to return to the deck. For a deck shared with others, the same URL
scheme works from any static host with HTTP Range support (e.g. GitHub Pages, for files
under 100 MB); use H.264 files so that Safari can play them.

Tests: `node --test web/tests/unit.test.mjs` (modules, against the fixtures) and,
with `python3 web/serve.py 8765` running, `node web/tests/run_browser.mjs` (decoding
and rendering in headless Chrome; `run_browser.mjs "bench.html?src=/examples/FILE.4dv"`
reports decode timing).

## Licence

The software (Python tools, macOS player, web player) is licensed under the
[Apache License 2.0](LICENSE). The format specification and manifest schema in
[spec/](spec/) are licensed under [CC BY 4.0](spec/LICENSE): anyone may implement the
4DV format, in open or proprietary software, without a licence or royalty.
Copyright 2026 Daniel Price.
