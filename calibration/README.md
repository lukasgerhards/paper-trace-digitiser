# calibration/ — calibrating the digitiser to a new graph type

`calibrate_graph.m` is an **advisory** helper. Point it at one sample scan of
a new graph type and it measures a few image properties, then tells you which
`tracer_params` toggles/thresholds and which starter profile those
measurements *suggest*. It never runs or changes the digitiser — you stay in
control of what actually gets applied.

## What it does

Given a single scan it measures, each step isolated so one failure just
degrades that field to `[]` / `'undetected'`:

| # | Measures | Suggests | How |
|---|----------|----------|-----|
| 1 | raw size `H x W x C` + aspect ratio vs the default resize/crop | whether the graph-specific `cropRect` still fits | `size` + aspect comparison |
| 2 | fraction of red-hued pixels | `red_suppress_enabled` on/off | HSV hue/sat logic mirroring `tracer_utils.suppress_red_grid` |
| 3 | how far the darkest ink sits below local paper (`0-255`) | `darkness_threshold` band + `'faint pencil'` vs `'dark/thick'` | `tracer_utils.normalize_local_contrast` + darkest connected components |
| 4 | x/y axis lengths, origin, endpoints | whether geometry matches the default graph | real preprocessing + `tracer_utils.find_axes` |
| 5 | fraction of ink that is long straight structure | `grid_suppress_enabled` on/off | morphological opening with a long line strel |

From those it picks one recommended starter profile —
`pencil_grid` | `dark_line` | `no_grid` — and lists any overrides needed on
top of it.

## Run it on a sample scan

```matlab
setup_paths();                                  % puts calibration/ on the path
report = calibrate_graph('/path/to/sample_scan.jpeg');
```

That prints a human-readable block and returns everything in `report`. `report`
mode is the default; nothing is written.

## Read the report

Each line reads `measured <X> = <value>  ->  suggests <param/toggle> = <value>`,
for example:

```
measured red-hue fraction  = 0.0007  ->  suggests red_suppress_enabled = false
measured ink dip (typical) = 22.4  (darkest 41.0, 128 comps) [0-255]  ->  looks "faint pencil"
                             ->  suggests darkness_threshold = 5  (band 4-8)
measured grid-line frac    = 0.012  (740/61230 ink px long-straight)  ->  suggests grid_suppress_enabled = false

-> RECOMMENDED PROFILE: no_grid
   overrides beyond no_grid:
     darkness_threshold = 5
   (ADVISORY only - verify against your scans before trusting output)
```

The same information is in the returned struct: `report.geometry`,
`report.red`, `report.ink`, `report.axes`, `report.grid`,
`report.recommended_profile`, `report.recommended_overrides` (overrides vs the
`tracer_params()` defaults), and `report.profile_extra_overrides` (overrides
beyond the chosen profile).

Watch for the `!` warning lines: an aspect-ratio mismatch or an axis length far
from expected means the fixed `cropRect` / graph geometry probably differs from
the default, and you should re-check the crop before trusting anything else.

## Save and edit a starter profile

```matlab
report = calibrate_graph('/path/to/sample_scan.jpeg', 'write');
```

`'write'` mode additionally writes `config/profiles/profile_<stem>.m` (stem
from the filename), containing the recommended overrides as an **editable
starter**, each line commented
`% auto-suggested by calibrate_graph - verify against your scans`.

That file is a normal profile function returning an override struct. To use it:

```matlab
p = apply_overrides(tracer_params(), profile_<stem>());
[y, ax] = digitize_graph(imgPath, x_points, p);
```

or add `'<stem>'` to the valid-name list in `config/profiles/get_profile.m`
if you want `get_profile('<stem>')` to load it by name.

## It advises, it does not auto-tune

`calibrate_graph` makes **no** changes to the digitiser or to
`tracer_params.m`, and its thresholds are heuristics, not tuned values. Treat
every suggestion as a starting point and verify it against your own scans (e.g.
with `diagnose_image` and the `_extracted.jpeg` overlay) before relying on the output.
