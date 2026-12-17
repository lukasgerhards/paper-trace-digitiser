function p = tracer_params()
% TRACER_PARAMS  All tweakable parameters for the trace digitiser.
%
%   p = tracer_params()
%
%   Fields are grouped by PIPELINE STAGE (matching tracer/stages/*.m):
%     IMAGE GEOMETRY  -> load/crop (digitize_graph.m)
%     STAGE 1  PREPROCESSING    -> stages/preprocess_image.m
%     STAGE 2  AXIS DETECTION   -> stages/detect_axes.m
%     STAGE 3  TRACING          -> stages/trace_line.m
%     STAGE 4  POST-PROCESSING  -> stages/postprocess_trace.m
%     STAGE 5  OUTPUT           -> stages/fit_output.m
%   Grouping is documentation only; the struct is a flat set of fields.

%% ===== IMAGE GEOMETRY =====
% Read by digitize_graph.m (load/crop), preprocess_image.m, detect_axes.m.

p.image_size = [640, 860];
p.cropRect   = [64.51, 40.0, 753.98, 780.0];

%% ===== STAGE 1: PREPROCESSING =====
% Consumed by stages/preprocess_image.m and its tracer_utils helpers
% (preprocess, remove_grid_dots, suppress_red_grid, suppress_grid_lines,
%  normalize_local_contrast).

% =====================================================================
%  CONTRAST ADJUSTMENT  (AXIS detection path only)
% =====================================================================

p.gray_contrast = [0.40 0.60];
p.gray_gamma    = 1.5;

p.rgb_low  = [.1 .2 0];
p.rgb_high = [.9 .8 1];
p.rgb_gray_contrast = [0.40 0.60];

% =====================================================================
%  GAUSSIAN BLUR
% =====================================================================
%   gaussian_sigma       : axis path — heavy blur helps Hough
%   trace_gaussian_sigma : trace path — enough to suppress scanner
%       noise and JPEG artifacts, but not enough to smear the pencil.
%       0.7 is the sweet spot: 0.5 was too sharp (paper texture leaks
%       through), 1.5 caused the rightward delay artifact.

p.gaussian_sigma       = 1.5;
p.trace_gaussian_sigma = 0.7;

% =====================================================================
%  PRE-THRESHOLD GRID DOT REMOVAL
% =====================================================================
% Removes grid dots from the grayscale BEFORE normalization/thresholding.
% This cleans the image so the normalization and threshold see only
% pencil marks and paper.  Supplement to bwareaopen, NOT a replacement.

p.dot_removal_enabled    = true;
p.dot_max_area           = 200;    % conservative — only remove small isolated dots
p.dot_max_axis           = 20;     % keep short: pencil fragments must survive
p.dot_max_eccentricity   = 0.80;   % lowered from 0.85 — be stricter about what's a "dot"
p.dot_dark_threshold     = 8;
p.dot_inpaint_radius     = 2;      % smaller inpaint to avoid eating nearby pencil
p.dot_min_pencil_length  = 30;     % safety: components >= 30px long axis are never removed

% =====================================================================
%  LOCAL CONTRAST NORMALIZATION  (TRACE detection path)
% =====================================================================
%   Replaces adaptthresh. Divides the grayscale by a large-radius
%   Gaussian blur of itself, flattening the background to ~1.0.
%   Pencil marks become uniform dips below 1.0.
%
%   norm_sigma     : Gaussian sigma for background estimation.
%       25 spans ~150px (6*sigma), covering several grid cells.
%       Larger = more robust to illumination variation but may
%       over-smooth near axes. Smaller = more local adaptation.
%
%   norm_threshold : pixels below this in the normalized image are
%       foreground.  Higher = more sensitive (catches fainter pencil).
%       0.99 (the default) treats pixels >1% (a few intensity units)
%       darker than paper as pencil.  Grid dots that leak through are
%       handled downstream by bwareaopen + suppress_grid_lines.
%       Lower (0.97) if too much noise leaks in; raise toward 1.0 if
%       faint pencil is being lost.

p.norm_sigma     = 25;
p.norm_threshold = 0.99;

% B_trace uses the same threshold as B_nonsmooth. It is still more
% sensitive in practice because it applies light Gaussian blur (0.7)
% before thresholding, which smooths out noise and makes faint pencil
% more detectable. A separate higher threshold (0.995) was tried but
% caused grid line fragments to leak into B_trace.
p.norm_threshold_trace = 0.99;

% Legacy: adapt_sensitivity and adapt_neighborhood are still used
% by B_sensitive (the fallback binary in the digitiser).
p.adapt_sensitivity  = 0.58;
p.adapt_neighborhood = [31, 31];

% =====================================================================
%  SENSITIVE FALLBACK CONTRAST
% =====================================================================

p.sensitive_contrast = [0.60 0.97];
p.sensitive_min_area = 50;

% =====================================================================
%  GRID LINE SUPPRESSION  (binary-level, after thresholding)
% =====================================================================

% Master on/off for the morphological grid-LINE suppression in
% tracer_utils.suppress_grid_lines (applied to B_trace, B_nonsmooth and
% B_sensitive). true = current behaviour (suppression runs). Set false
% for gridless paper where there are no printed grid lines to remove.
p.grid_suppress_enabled = true;

% IMPORTANT: length must be longer than any pencil segment that stays
% perfectly horizontal. Grid lines span the full graph width (~700px).
% A pencil line rarely stays dead-horizontal for >150px, even for
% people who draw flat sections. The old value (60) was eating
% horizontal pencil segments, causing skeleton gaps and drift.
p.grid_suppress_length = 150;
p.grid_dot_bridge      = 8;

% =====================================================================
%  RED GRID LINE SUPPRESSION  (RGB images only)
% =====================================================================

p.red_suppress_enabled = true;
p.red_hue_range = [0.05, 0.95];
p.red_sat_min   = 0.20;

% =====================================================================
%  PREPROCESSING / BINARISATION
% =====================================================================

p.pad_fraction = 0.05;

% SEPARATE area thresholds for axis vs trace.
%   min_area_axes  = 500 : strict, only thick printed axes survive
%   min_area_trace = 200 : moderate, kills noise/dot remnants but
%       preserves pencil fragments >=70px long x 3px wide (=210 px²).
%       The previous value of 30 was catastrophically low — scanner
%       noise, paper texture, and JPEG artifacts all survived, flooding
%       the skeleton with false fragments.
%       The original value of 500 was too high — faint pencil sections
%       (light pressure, ~150px long x 3px = 450px²) got deleted.
%       200 is the compromise.
p.binarise_min_area_axes   = 500;
p.binarise_min_area_trace  = 200;

%% ===== STAGE 2: AXIS DETECTION =====
% Consumed by stages/detect_axes.m and tracer_utils.find_axes /
% extend_line_to_binary / erase_axis_lines / erase_axis_from_gray.

% =====================================================================
%  AXIS DETECTION (Hough transform)
% =====================================================================

p.hough_num_peaks      = 5;
p.hough_peak_threshold = 0.3;
p.hough_fill_gap       = 50;
p.hough_min_length     = 400;
p.axis_max_angle       = 45;
p.axis_ortho_threshold = 0.1;

p.axis_exclusion_margin = 5;

% Expected x-axis length in pixels (in resized image space).
% Measured from correctly-detected graphs (747-750 px across 12 dims).
% If the detected x-axis is >5% shorter than this, it gets extended.
% Set to 0 to disable (diagnostic mode: just prints detected length).
p.xaxis_expected_len = 750;
p.yaxis_expected_len = 525;  % set to the value from a good reference image

% After axis detection, the actual printed axis ink is erased from
% binaries with a band this many pixels wide on each side of the
% detected line.
%   3 : tight — only removes the axis ink itself (~7px band)
%   4 : moderate — covers a typical axis + anti-aliasing (~9px band)
%   6 : wide — catches thick axes with anti-aliased edges (~13px band)
%
% B_nonsmooth and B_sensitive use the wider band (hw=6) because the
% skeleton must not contain axis fragments.
% B_trace uses a NARROWER band (hw=3) because it's the most sensitive
% binary — a wide erasure kills faint pencil drawn close to the axis
% (e.g., 5-6px away).  The printed axis is typically ~4px wide, so
% hw=3 covers it plus a 1px anti-aliasing margin.
p.axis_erase_half_width       = 6;
p.axis_erase_half_width_trace = 3;
p.skeleton_min_area = 10;

%% ===== STAGE 3: TRACING =====
% Consumed by stages/trace_line.m (the 5-priority sequential tracer).

% =====================================================================
%  EXPANDED START SEARCH
% =====================================================================

p.start_left_of_yaxis = 50;
p.start_right_of_yaxis = 50;
p.start_along_xaxis = 50;

% =====================================================================
%  SEQUENTIAL TRACER
% =====================================================================

p.ink_val_vert  = 3;
p.ink_val_horiz = 2;
p.ink_val_bg_radius = 30;

% --- P1 skeleton cross-check master toggle ---
% Master on/off for the P1 skeleton<->B_sensitive cross-check in
% trace_line.m (the block that validates skeleton pixels against
% B_sensitive before committing them). true = current behaviour
% (cross-check runs). Set false for thick/dark ink where the skeleton
% is unambiguous and the cross-check only slows things down.
p.skeleton_crosscheck_enabled = true;

% --- P1 B_sensitive cross-check ---
% When the skeleton has a pixel AND B_sensitive also has pixels in
% that column, the skeleton pixel must be within this distance of
% B_sensitive's nearest pixel. If not, the skeleton is likely on
% grid debris and P1 is rejected (falls through to P2+).
% When B_sensitive has NO pixels in the column, the skeleton is
% trusted unconditionally.
p.p1_bsens_max_dist = 5;

% --- P1 slope-aware candidate selection ---
% Uses recent trace slope to predict where the pencil should be.
% Skeleton and B_sensitive pixel selection anchors on predicted_y
% instead of last_known_y, preferring candidates along the trajectory
% over candidates on horizontal grid lines.
p.slope_window     = 8;   % recent trace points for linear regression
p.slope_min_points = 3;   % minimum points before slope is used

% --- Priority 2: B_sensitive 2D box search ---
% NARROW x-range to prevent rightward drift. When the box extends
% far ahead (old: 25px), Priority 2 grabs y-values from future
% columns. On sloping/horizontal sections where the skeleton has
% gaps (from grid suppression), this consistently shifts the trace
% rightward because the recorded y belongs to a position ahead of
% the current column.
%
% With box_ahead=8, the maximum y-offset from look-ahead is small
% (~1-2px even on steep lines). When the pencil truly has a longer
% gap, Priority 3 (raw grayscale darkness search) handles it at
% the exact current column — no x-offset at all.
p.box_ahead  = 8;
p.box_behind = 3;

p.search_radius = 30;
p.darkness_threshold = 5;
p.max_gap_width = 150;  % increased from 50 — allows coasting through
                        % long sparse sections (e.g., pencil on grid line)

% B_sensitive extended radius: catches sharp spikes beyond search_radius.
% Far candidates (>search_radius from last_known_y) require lookahead
% confirmation to prevent false jumps to debris.
p.bsens_extended_radius = 80;   % max distance B_sensitive can reach
p.bsens_ext_confirm     = 3;    % lookahead columns for far candidate
p.bsens_ext_need        = 2;    % need this many confirmed to accept

% --- Priority 3: B_trace column search ---
% B_trace is the most sensitive binary (local contrast normalization,
% narrow axis erasure hw=3). P3 searches a vertical strip of B_trace
% around last_known_y. This catches faint pencil near the x-axis that
% B_nonsmooth and B_sensitive miss.

% --- Priority 4: Vertical bridge ---
% When the gap exceeds vert_bridge_gap_trigger columns, the pencil
% has genuinely gone somewhere (vertical drop, faint section). P4
% searches a tall narrow band in the normalized grayscale to find
% where the line continues.
p.vert_bridge_gap_trigger = 3;    % columns of gap before P4 activates (was 8 — faster response to sharp turns)
p.vert_bridge_range       = 120;  % vertical search range (px) from last_known_y
p.vert_bridge_horiz       = 8;    % horizontal half-width of the search band
p.bridge_lookahead        = 5;    % columns to check ahead for confirmation of bridge target
p.bridge_lookahead_confirm = 2;   % need this many of lookahead columns to have B_sensitive/B_trace support

% --- X-axis latch guard ---
% Prevents the trace from snapping to x-axis ink remnants that survived
% axis erasure. When a candidate point suddenly jumps toward the x-axis
% (closer than latch_dist AND the jump exceeds latch_jump), the guard
% overrides it to coast just above the axis.
p.xaxis_latch_enabled  = true;
p.xaxis_latch_dist     = 8;    % px: if candidate is within this of x-axis -> suspect (was 15 — too eager)
p.xaxis_latch_jump     = 10;   % px: minimum inward jump to trigger the guard (was 8 — stricter)
p.xaxis_coast_margin   = 5;    % px: coast this far above the x-axis y-value
p.xaxis_latch_ink_bypass = true; % if genuine pencil darkness at candidate, allow it

% --- Hard x-axis floor ---
% Unconditionally clamp all trace points to stay at or above the
% x-axis.  The graph can never have y < 0 in output space, so no
% traced point should ever be on the wrong side of the x-axis.
p.xaxis_hard_floor = true;

% --- Horizontal coast (Priority 5) ---
% When P1-P3 fail and P4 hasn't triggered, coast forward at
% last_known_y instead of leaving a gap. P4 vertical bridge still
% fires (after gap_trigger columns) to redirect the coast to where
% the line actually went.
p.horizontal_coast = true;

% --- Near-axis coast snap ---
% When P5 activates and last_known_y is within coast_snap_dist of the
% x-axis, snap the coast to the axis itself (y = x-axis row).
% Rationale: if the person drew near 0, they meant 0. Coasting
% at a position slightly above the axis risks drifting to the next
% grid line. Snapping to the axis outputs y ≈ 0.
p.coast_snap_to_axis      = true;
p.coast_snap_dist         = 6;    % px: snap if last_known_y is within this of x-axis (was 15 — way too eager, pulled trace down from pencil lines near axis)

% --- Continuity check ---
% Prevents P2/P3 from jumping to grid lines by comparing candidates
% against the running average of recent trace positions.  If the
% candidate deviates more than continuity_max_dev from the average
% of the last continuity_window points, it is rejected.
p.continuity_window  = 20;   % number of recent trace points to average
p.continuity_max_dev = 12;   % max allowed deviation (px) from running avg

% --- B_sensitive consistency check ---
% When a fallback source (skeleton/B_trace/gray_norm) provides a candidate,
% verify it doesn't contradict B_sensitive in nearby columns. If B_sensitive
% has pixels nearby and the candidate is far from all of them, reject it.
p.bsens_consist_hw   = 3;    % columns to check on each side
p.bsens_consist_tol  = 15;   % max distance (px) from nearest B_sensitive pixel

%% ===== STAGE 4: POST-PROCESSING =====
% Consumed by stages/postprocess_trace.m (the trace-refinement passes).

% --- Post-processing snap: B_sensitive preference ---
% The snap pass refines trace positions by nudging toward the nearest
% binary pixel. B_sensitive is cleaner (no grid debris) than B_trace,
% so we check B_sensitive first and only fall back to B_trace when
% B_sensitive has nothing nearby.
p.pp_prefer_bsens = true;

% --- Post-processing: vertical stroke detection ---
% Detects vertical pencil strokes in B_sensitive and snaps the trace
% to the far end. Replaces the old jump-lookback approach with direct
% evidence from the binary: if a tall connected run of pixels exists
% and the trace converges to the far end, the transition is sharpened.
p.pp_vert_stroke       = true;
p.pp_vs_min_height     = 30;   % min connected run height (px) to count as vertical stroke
p.pp_vs_lookahead      = 12;   % columns ahead to check for trace convergence
p.pp_vs_converge_tol   = 15;   % trace must be within this of far_end to count as converged
p.pp_vs_stable_win     = 5;    % columns before: trace must be stable (low variance)
p.pp_vs_stable_tol     = 8;    % max y-range in the stable window
p.pp_vs_connect_gap    = 3;    % max gap in B_sensitive run to still count as connected

% --- Post-processing: backward trace from transitions ---
% When the pencil drops/rises slightly backwards, the tracer overshoots
% on the old level. This pass traces B_sensitive backwards from the
% post-jump position to find where the pencil actually went, then
% rewrites the trace to follow the actual pencil path.
p.pp_backtrace         = true;
p.pp_bt_min_jump       = 20;   % min |dy| to detect a transition worth backtracing
p.pp_bt_max_cols       = 25;   % max columns to trace backwards
p.pp_bt_connect_tol    = 8;    % max vertical gap (px) between connected pixels

% --- Post-processing: missed bump recovery ---
% Detects slim bumps (sharp spikes up or down) that the tracer bridged
% over. Scans for B_sensitive evidence far from the trace and rewrites
% the trace to follow the actual pencil peak.
p.pp_bump_recover      = true;
p.pp_bump_min_height   = 25;   % min distance (px) from trace to B_sensitive peak
p.pp_bump_max_width    = 25;   % max columns a bump can span
p.pp_bump_min_cols     = 3;    % min columns with far B_sensitive evidence
p.pp_bump_connect_gap  = 3;    % max gap in B_sensitive run (same as vs_connect_gap)
p.pp_bump_var_min      = 5;    % min peak-row variation across bump (filters grid debris)
p.pp_bump_already_tol  = 0.4;  % skip if trace already deviates > this fraction of bump height

% --- Post-processing: sparse horizontal bridge ---
% Bridges gaps in the trace when segments on both sides are at a similar
% y-level (the person drew on a grid line with sparse evidence).
% Also extends the trace start if it begins late.
p.pp_hbridge       = true;
p.pp_hb_max_dy     = 15;    % max y-difference to count as "same level"
p.pp_hb_min_gap    = 10;    % min column gap to trigger bridge
p.pp_hb_max_gap    = 200;   % max column gap to bridge

% --- Post-processing: peak sharpening ---
% At spike tips, the ascending and descending pencil lines converge into
% one line. The tracer often stops short of the true tip because lookahead
% sees the line going back down. This pass finds local peaks and extends
% them to the true B_sensitive tip.
p.pp_peak_sharpen      = true;
p.pp_ps_peak_window    = 8;     % half-window to detect local peaks (wider catches broader spikes)
p.pp_ps_min_prominence = 6;     % min height difference to count as a peak
p.pp_ps_connect_gap    = 6;     % max gap in B_sensitive run (tolerates fragmented tips)
p.pp_ps_search_cols    = 5;     % columns around peak to search for tip (wider for converged lines)
p.pp_ps_min_extend     = 1;     % any extension is worth applying
p.pp_ps_walk_gap       = 20;    % max gap (px) to jump during flood-fill walk toward tip

% --- Post-processing: grid-aware support audit ---
% Checks every trace point for binary support. Uses known grid line
% positions to distinguish pencil from grid debris. Fixes two problems:
%   1. False shoot-ups to grid lines (unsupported jumps → snap back)
%   2. Missed bumps (unsupported flat runs → search for pencil evidence)
p.pp_support_audit     = true;
p.pp_sa_num_gridlines  = 9;     % internal horizontal grid lines (10% intervals)
p.pp_sa_grid_halfwidth = 8;     % px: band around each grid line position
p.pp_sa_support_tol    = 8;     % px: vertical distance to count as "supported"
p.pp_sa_grid_support_tol = 4;   % px: tighter tolerance at grid lines (needs closer match)
p.pp_sa_min_run        = 5;     % min consecutive unsupported points to act on
p.pp_sa_neighbor_cols  = 3;     % columns left/right to check for support
p.pp_sa_bump_search_radius = 60; % px: how far from trace to search for missed bumps

%% ===== STAGE 5: OUTPUT =====
% Consumed by stages/fit_output.m (coordinate transform + spline fit).

% =====================================================================
%  SPLINE FITTING
% =====================================================================

p.spline_smoothing = 1 - 1e-8;

end
