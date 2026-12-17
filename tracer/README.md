# tracer/ — the digitisation pipeline

[`digitize_graph.m`](digitize_graph.m) is a thin **orchestrator**: it loads and crops the
scan, then calls five stage modules in [`stages/`](stages/) in order, and returns the
1000-point trace. All tunable numbers live in [`tracer_params.m`](tracer_params.m),
grouped by the stage that consumes them; shared helpers (preprocessing, axis geometry,
coordinate transforms) live in [`tracer_utils.m`](tracer_utils.m).

```
digitize_graph(imgPath, x_points, [profile|overrides])
  load + crop
    → preprocess_image   (stage 1)
    → detect_axes        (stage 2)
    → trace_line         (stage 3)
    → postprocess_trace  (stage 4)
    → fit_output         (stage 5)   → 1000-point y-values
```

The 3rd argument is optional: omit it for the defaults, pass an **override struct**
(merged onto the defaults via [`../config/apply_overrides.m`](../config/apply_overrides.m)),
or pass a **profile name** as char/string (loaded via
[`../config/profiles/get_profile.m`](../config/profiles/get_profile.m)).

## The five stages

| # | Stage | What it does |
|---|-------|--------------|
| 1 | [`stages/preprocess_image.m`](stages/preprocess_image.m) | Binarises the cropped scan into the tracer's binary layers. Optionally suppresses the red printed grid, removes grid dots, normalises local contrast, and thresholds — producing `B_trace` (most sensitive), `B_nonsmooth`, `B_sensitive` (fallback), and `B_axes` (for axis detection). |
| 2 | [`stages/detect_axes.m`](stages/detect_axes.m) | Finds the x- and y-axes with a Hough transform, extends them to their expected lengths, and takes their intersection as the origin. Erases the printed axis ink from the binaries, masks everything to the graph interior, builds the axis-erased grayscales, and skeletonises `B_nonsmooth` into the graph-interior skeleton the tracer walks. |
| 3 | [`stages/trace_line.m`](stages/trace_line.m) | The **5-priority sequential tracer**: walks left→right one pixel column at a time, holding `last_known_y`, and at each column takes the first strategy that succeeds (see below). |
| 4 | [`stages/postprocess_trace.m`](stages/postprocess_trace.m) | Correction passes over the raw trace: snap-to-binary, vertical-stroke sharpening, backward-trace from transitions, missed-bump recovery, sparse horizontal bridging, peak sharpening, ceiling/floor clamps, grid-aware support audit, and tail extension. Each pass is gated on its own `pp_*` toggle. |
| 5 | [`stages/fit_output.m`](stages/fit_output.m) | Affine-transforms the pixel trace onto the detected (possibly tilted) axes into normalised [0,1] data coordinates, fits a near-interpolating smoothing spline, and samples it at the requested x-points → the 1000-point output. |

### The 5-priority tracer (stage 3)

At each column the tracer tries these in strict order; the first that succeeds records the
point:

- **P1 — skeleton.** Take the skeleton pixel, ink-validated against the raw grayscale and
  (optionally) cross-checked against `B_sensitive`.
- **P2 — sensitive box.** 2D box search in `B_sensitive` (with an extended radius and
  lookahead confirmation for far candidates).
- **P3 — trace column.** Single-column search (`B_sensitive` first, faint `B_trace`
  fallback) — catches pencil near the x-axis the others miss.
- **P4 — vertical bridge.** When a gap opens, scan a tall narrow band to find where the
  line continues (e.g. a vertical drop).
- **P5 — coast.** Hold `last_known_y` forward; snap onto the x-axis when within
  `coast_snap_dist` of it.

## Shared tracer for diagnostics

The diagnostics [`../image/diagnose_image.m`](../image/diagnose_image.m) and
[`../image/visualize_pipeline.m`](../image/visualize_pipeline.m) call the **same**
[`stages/trace_line.m`](stages/trace_line.m) as the digitiser, so the priority-coloured
diagnostic reflects exactly what a real run does.

---

For the full parameter reference, see the comments in
[`tracer_params.m`](tracer_params.m).
