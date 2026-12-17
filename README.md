# paper-trace-digitiser

A MATLAB tool that turns **hand-drawn traces on scanned paper graphs** into numerical
time series. Give it a scan of a pre-printed graph (x-axis = time, y-axis = intensity
0–10) with a continuous pencil or pen line drawn on it, and it returns the line as
**1000 evenly spaced y-values**, plus an overlay image to check the result by eye.

It is built for faint pencil on gridded paper: it finds the axes, separates the drawn
line from printed grid lines and dots, follows the line left to right with several
fallback strategies, and fits a smooth curve to the result.

Developed by **Lukas-Daniel Gerhards** (2026).

## Requirements

MATLAB with the **Image Processing Toolbox** and the **Curve Fitting Toolbox**
(check with `ver`).

## Quickstart

```matlab
setup_paths                       % always first: adds all subfolders to the path

% One image, with a step-by-step diagnostic figure:
diagnose_image('path/to/scan.jpeg')

% Every *.jpeg in a folder: set imageDir at the top, then run
open run/run_single.m
```

For each input `foo.jpeg` the tool writes, next to the input:

| Output | Contents |
|--------|----------|
| `foo.txt` | 1000 comma-separated y-values (the digitised trace) |
| `foo_extracted.jpeg` | the digitised trace drawn over the original scan |

To flag traces that may need a manual look, run
`acc_detection('path/to/folder')`: it measures how much of each digitised trace is
supported by ink in the scan.

## Folder map

```
setup_paths.m        adds all subfolders to the MATLAB path
run/run_single.m     digitise all images in one folder
tracer/              the algorithm: digitize_graph.m (orchestrator), tracer_params.m
                     (all tunable settings), stages/ (preprocess, axes, trace, postprocess, fit)
config/              x-axis layout (get_session_params.m) and named setting profiles
calibration/         helper that suggests settings for a new graph type
image/               single-image processing, diagnostic and overlay figures
evaluation/          ink-support check for finished traces
docs/                adapting-to-your-graphs.md
```

## Adapting to your graphs

Start with the profiles in `config/profiles/` (`pencil_grid`, `dark_line`, `no_grid`)
and the guide in [`docs/adapting-to-your-graphs.md`](docs/adapting-to-your-graphs.md).
`calibration/calibrate_graph.m` suggests axis settings from one sample scan.

## Citation

If you use this tool in research, please cite it:

> Gerhards, L.-D. (2026). *paper-trace-digitiser* (Version 1.0) [Computer software].
> GitHub. https://github.com/lukasgerhards/paper-trace-digitiser

GitHub's "Cite this repository" button gives the same reference from `CITATION.cff`.

## Licence

MIT, see [`LICENSE`](LICENSE).
