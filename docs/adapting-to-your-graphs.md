# Adapting the digitiser to your graphs

This tool is tuned for one specific graph type: **faint pencil on pre-printed grid paper,
x-axis = time, y-axis = intensity 0–10**. If your scans differ, this checklist walks
through every graph-dependent assumption, how to **measure** it on one of your scans, the
`tracer_params` field (or toggle) it maps to, and which profile to start from.

**The fastest way in:** run the calibrator on one sample scan and let it read most of these
off for you:

```matlab
setup_paths
report = calibrate_graph('/path/to/your/scan.jpeg');   % advisory only — nothing is applied
```

It prints a `measured <X> = <value>  ->  suggests <param> = <value>` line per item below,
plus a single recommended starter profile. See [`../calibration/README.md`](../calibration/README.md).

Every value in [`../tracer/tracer_params.m`](../tracer/tracer_params.m) is grouped under a
`%% ===== ... =====` section header — an `IMAGE GEOMETRY` block plus one section per pipeline
stage — matching the part of the pipeline that reads it.

---

## The checklist

Each row: what the pipeline **assumes**, how `calibrate_graph` **measures** it, the
`tracer_params` **field/toggle**, and the **profile** to start from.

### 1. Image size & crop — graph placement / scan resolution

- **Assumes:** every scan resizes to `image_size = [640, 860]`, then a fixed
  `cropRect = [64.51, 40.0, 753.98, 780.0]` isolates the graph. This crop is
  **graph-specific** — it assumes the graph sits in the same place on every sheet.
- **Measure:** `calibrate_graph` reports raw `H x W x C` and compares the raw **aspect
  ratio** to the default. A `MISMATCH` / `!` warning means the fixed crop will cut your
  scans differently.
- **Params:** `image_size`, `cropRect` (IMAGE GEOMETRY section).
- **Start from:** any profile — then re-measure `cropRect` by eye on a cropped preview
  (all profiles inherit these defaults). Get this right first; a wrong crop breaks
  everything downstream.

### 2. Red printed grid — coloured grid ink

- **Assumes:** the printed grid is **red**, and red-hued pixels can be suppressed before
  graying so they don't compete with the pencil.
- **Measure:** `calibrate_graph` reports the **red-hue fraction**; ~0 ⇒ no red grid.
- **Toggle:** `red_suppress_enabled`. Hue/saturation bands: `red_hue_range`, `red_sat_min`
  (RED GRID LINE SUPPRESSION section). If your grid is a different colour, adjust
  `red_hue_range` to that hue; if there's no coloured grid, set `red_suppress_enabled = false`.
- **Start from:** `no_grid` (turns this off) if there's no printed grid at all.

### 3. Grid LINES — long straight printed rulings

- **Assumes:** printed grid **lines** span the full graph and must be morphologically
  removed so the tracer doesn't follow them. `grid_suppress_length` must stay **longer**
  than any dead-horizontal pencil segment (default 150 px; grid lines run ~700 px, pencil
  rarely stays flat that long).
- **Measure:** `calibrate_graph` reports the **grid-line fraction** (fraction of ink that
  is long-straight structure); low ⇒ no printed grid lines.
- **Toggle:** `grid_suppress_enabled`; length `grid_suppress_length` (GRID LINE
  SUPPRESSION section). If your grid cells are a very different size, retune the length so
  it exceeds your longest flat pencil run but still catches the rulings.
- **Start from:** `no_grid` (sets `grid_suppress_enabled = false`) for plain paper.

### 4. Grid DOTS — printed dot grid

- **Assumes:** small isolated printed **dots** exist and should be inpainted out before
  thresholding, without eating short pencil fragments.
- **Measure:** no dedicated calibrator readout — inspect
  [`../image/visualize_pipeline.m`](../image/visualize_pipeline.m) panel 3 (the dot mask),
  or [`../image/diagnose_image.m`](../image/diagnose_image.m), to see what's flagged as a dot.
- **Toggle:** `dot_removal_enabled`; size guard `dot_max_area` (default 200 px²; only small
  isolated blobs are removed) plus `dot_min_pencil_length` (PRE-THRESHOLD GRID DOT REMOVAL
  section). If your dots are larger, raise `dot_max_area`; if there are none, turn removal off.
- **Start from:** `no_grid` (sets `dot_removal_enabled = false`).

### 5. Ink darkness — pencil vs pen/marker

- **Assumes:** the line is **faint pencil**, only a few intensity units below paper, so the
  contrast normalisation and thresholds are aggressive.
- **Measure:** `calibrate_graph` reports the **ink dip** below local paper (0–255) and
  classifies it `faint pencil` vs `dark/thick`, suggesting a `darkness_threshold` band.
- **Params/toggle:** `darkness_threshold` (STAGE 3 tracer; darkness gap to count a pixel as
  ink), `norm_threshold` (STAGE 1; local-contrast foreground cutoff), and
  `skeleton_crosscheck_enabled` (STAGE 3; the P1 skeleton↔`B_sensitive` cross-check — noise
  insurance for faint pencil, mostly redundant for dark ink).
- **Start from:** `dark_line` for thick/dark ink — it raises `darkness_threshold` to 15,
  eases `norm_threshold` to 0.985, and turns `skeleton_crosscheck_enabled` off. (These are
  starting points, not tuned — calibrate against your scans.)

### 6. Axis detection — axis lengths & placement

- **Assumes:** thick printed x/y axes exist, are near-orthogonal, and hit expected lengths
  (`xaxis_expected_len = 750`, `yaxis_expected_len = 525` px in resized space); a detected
  axis shorter than expected is **extended** to that length.
- **Measure:** `calibrate_graph` runs the real axis detection and reports **x/y axis
  lengths, origin, and endpoints**, flagging lengths far from expected (or
  `axes = undetected` if detection fails).
- **Params:** `hough_min_length` (min Hough segment length), `hough_fill_gap`,
  `axis_max_angle`, plus `xaxis_expected_len` / `yaxis_expected_len` (AXIS DETECTION
  section). Set the two expected lengths from a **correctly-detected** scan of your own
  graph; set either to 0 to disable extension (diagnostic mode). Lower `hough_min_length`
  if your axes are shorter than the default.
- **Start from:** any profile (axis params are shared defaults); re-measure the expected
  lengths on your graph.

### 7. Near-axis behaviour — traces that hug the baseline

- **Assumes:** a pencil line drawn very close to y = 0 was **meant** to be at 0, so the
  coast snaps onto the x-axis; and axis ink is erased more narrowly on the most sensitive
  binary to preserve pencil drawn a few px from the axis.
- **Measure:** visual — check in [`../image/diagnose_image.m`](../image/diagnose_image.m)
  whether near-baseline pencil is preserved or pulled onto the axis.
- **Params:** `coast_snap_to_axis`, `coast_snap_dist` (SEQUENTIAL TRACER section);
  `axis_erase_half_width` and the narrower `axis_erase_half_width_trace` (AXIS DETECTION
  section). If your traces legitimately sit just above a thick baseline, keep the trace
  erasure narrow and `coast_snap_dist` small so genuine low values aren't flattened to 0.
- **Start from:** any profile; adjust only if near-axis output looks wrong.

> Also worth knowing: `spline_smoothing` (STAGE 5 OUTPUT) controls the final fit — near 1.0
> is near-interpolating. Lower it if your traces are noisier and you want more smoothing.

---

## Workflow

1. **Calibrate.** `calibrate_graph('/path/to/scan.jpeg')` on one representative scan. Read
   the `measured → suggests` lines and the recommended profile. Fix the crop (item 1) and
   the expected axis lengths (item 6) first if they're flagged.
2. **Pick or copy a profile.** Use a built-in name directly
   (`digitize_graph(img, xr, 'no_grid')`), or run `calibrate_graph(scan, 'write')` to emit
   an editable `config/profiles/profile_<stem>.m` starter, then tweak it.
3. **Sanity-check your profile by eye.** Run `process_one_image` (or `run/run_single.m`)
   on a few scans and compare the digitised `_extracted.jpeg` overlay against the pencil
   by eye — the trace is only a 1-px line, so big deviations and hallucinations are easy
   to spot.
4. **Diagnose & adjust.** For any bad scan, run
   [`../image/diagnose_image.m`](../image/diagnose_image.m) — the 8 preprocessing panels
   show whether the pencil survived, the grid was removed, and the skeleton is continuous;
   the priority-coloured trace shows where it went wrong. Adjust the relevant
   `tracer_params` field, re-run, compare.

Treat every calibrator suggestion and every profile value as a **starting point** — verify
against your own scans before trusting a batch.

---

## For AI assistants

If you're an LLM helping a teammate retune this for a new graph type:

1. **Read [`../tracer/tracer_params.m`](../tracer/tracer_params.m) first** — it is grouped
   into `%% ===== STAGE N =====` sections with an inline comment on every field explaining
   what it does and its trade-offs. That is the single source of truth for tunable numbers;
   never invent a field.
2. **Run [`../calibration/calibrate_graph.m`](../calibration/calibrate_graph.m)** on a
   sample scan to ground your recommendations in measured values, not guesses. It is
   advisory and applies nothing.
3. **Use the three profiles as templates:**
   [`../config/profiles/profile_pencil_grid.m`](../config/profiles/profile_pencil_grid.m)
   (empty — the default),
   [`../config/profiles/profile_dark_line.m`](../config/profiles/profile_dark_line.m), and
   [`../config/profiles/profile_no_grid.m`](../config/profiles/profile_no_grid.m). Each is a
   small override struct — copy the pattern, don't edit `tracer_params.m` directly for a new
   graph type.
4. **Map the four master toggles** — `grid_suppress_enabled`, `dot_removal_enabled`,
   `red_suppress_enabled`, `skeleton_crosscheck_enabled` — to the checklist items above
   before touching any threshold.
5. **Check** any change by eye: run `process_one_image` on a few hand-checked scans and
   compare the `_extracted.jpeg` overlay against the pencil, and use
   [`../image/diagnose_image.m`](../image/diagnose_image.m) for anything that looks wrong.
