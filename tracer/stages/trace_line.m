function [trace_cols, trace_rows, priority_log] = trace_line(bins, skel, gray, axinfo, p)
% TRACE_LINE  5-priority sequential left-to-right tracer.
%
%   Walks the image one pixel column at a time (first_col..last_col),
%   maintaining last_known_y, and at each column tries five strategies in
%   strict priority order; the first that succeeds records a trace point:
%     P1  skeleton pixel, ink-validated against gray_raw, cross-checked
%         against B_sensitive (snaps to B_sensitive when it agrees)
%     P2  2D box search in B_sensitive (extended radius + vertical-stroke
%         override + lookahead / cross-binary confirmation)
%     P3  single-column search (B_sensitive first, B_trace fallback)
%     P4  vertical bridge scan over a wide band when a gap opens
%     P5  horizontal coast (holds last_known_y; snaps onto the x-axis
%         when within coast_snap_dist)
%
%   Stage 3 of the digitiser: the per-column priority cascade (plus its
%   start-detection preamble). It is called by the digitiser (digitize_graph)
%   and by the diagnostics (image/diagnose_image.m and
%   image/visualize_pipeline.m), so the priority-coloured diagnostic reflects
%   exactly what a real run does. All pre-processing (load / binarise / axis
%   detection / skeleton filtering) and all post-processing passes remain in
%   the caller.
%
%   INPUTS
%     bins   struct of binary images with fields:
%              .B_trace, .B_nonsmooth, .B_sensitive  (B_nonsmooth unused by
%              the loop; kept for a complete binary-image contract)
%     skel   the graph-interior-filtered skeleton
%     gray   struct of grayscales the loop reads:
%              .gray_raw (P1 ink validation + start detection),
%              .gray_clean (P2 latch ink bypass),
%              .gray_norm (P4c darkness fallback)
%     axinfo struct of axis geometry:
%              .xaxis_y (1xnCols precomputed per-column x-axis row values),
%              .line1   (x-axis line struct; start detection reads point2),
%              .origo   (axis intersection; start detection reads origo(1))
%     p      tracer parameter struct (unchanged)
%
%   OUTPUTS
%     trace_cols, trace_rows  1xN trace points (trimmed to trace_idx), in the
%                             same pixel coordinate frame as the caller.
%     priority_log            1xnCols, column-indexed; priority_log(col) is
%                             the priority (1..5) that committed at column col,
%                             0 if none. Additive instrumentation only: it
%                             never affects trace_cols/trace_rows. (A P4 bridge
%                             marks 4 at its success point, then the fall-
%                             through P5 coast overwrites the same column with
%                             5 when coasting is enabled -- mirrors the loop.)
%
%   EDGE CASES
%     - Empty skeleton column: P1 is skipped; the cascade falls through to
%       P2..P5 (or coasts if all fail).
%     - Gap coasting: once gap_count reaches max_gap_width, P2/P3/P4 are gated
%       off and only P5 coasting can extend the trace.
%     - Near-axis: P5 coast snaps onto the x-axis when within coast_snap_dist
%       (do_snap). P4 in this variant has NO near-axis suppression -- it fires
%       whenever gap_count is in [vert_bridge_gap_trigger, max_gap_width).
%     - Degenerate start: if no ink-validated skeleton start is found, the
%       start row falls back to the median skeleton row in first_col.

% --- Unpack struct fields into the locals the tracer loop uses. ---
B_trace     = bins.B_trace;
B_nonsmooth = bins.B_nonsmooth; %#ok<NASGU>  (kept for contract; loop unused)
B_sensitive = bins.B_sensitive;
filtered    = skel;
gray_raw    = gray.gray_raw;
gray_clean  = gray.gray_clean;
gray_norm   = gray.gray_norm;
xaxis_y     = axinfo.xaxis_y;
line1       = axinfo.line1;
origo       = axinfo.origo;

[nRows, nCols] = size(filtered);
search_radius      = p.search_radius;
max_gap_width      = p.max_gap_width;
darkness_threshold = p.darkness_threshold;

% --- ROBUST START DETECTION ---
col_has_skel = any(filtered, 1);
absolute_first = find(col_has_skel, 1, 'first');
last_col  = find(col_has_skel, 1, 'last');

% Ensure tracer extends at least to the x-axis endpoint
xaxis_end_col = round(line1.point2(1));
if isempty(last_col)
    last_col = min(xaxis_end_col, nCols);
elseif xaxis_end_col > last_col && xaxis_end_col <= nCols
    last_col = xaxis_end_col;
end
if isempty(absolute_first)
    absolute_first = max(1, round(origo(1)));
end

first_col = absolute_first;
last_known_y = [];

search_limit = min(absolute_first + p.start_right_of_yaxis, last_col);

for c = absolute_first:search_limit
    skel_rows = find(filtered(:, c));
    if ~isempty(skel_rows)
        for r_idx = 1:length(skel_rows)
            cand_y = skel_rows(r_idx);
            local_min = double(min(min(gray_raw(max(1, cand_y - p.ink_val_vert):min(nRows, cand_y + p.ink_val_vert), max(1, c - p.ink_val_horiz):min(nCols, c + p.ink_val_horiz)))));
            bg_median = double(median(gray_raw(max(1, cand_y - p.ink_val_bg_radius):min(nRows, cand_y + p.ink_val_bg_radius), c)));
            if (bg_median - local_min) >= darkness_threshold
                first_col = c;
                last_known_y = cand_y;
                break;
            end
        end
    end
    if ~isempty(last_known_y), break; end
end

if isempty(last_known_y)
    first_col = absolute_first;
    start_rows = find(filtered(:, first_col));
    last_known_y = round(median(start_rows));
end

trace_cols = zeros(1, nCols);
trace_rows = zeros(1, nCols);
priority_log = zeros(1, nCols);
trace_idx = 0;
gap_count = 0;

% Precompute flags
do_floor  = isfield(p, 'xaxis_hard_floor') && p.xaxis_hard_floor;
do_latch  = isfield(p, 'xaxis_latch_enabled') && p.xaxis_latch_enabled;
do_ink_bp = isfield(p, 'xaxis_latch_ink_bypass') && p.xaxis_latch_ink_bypass;
do_coast  = isfield(p, 'horizontal_coast') && p.horizontal_coast;
do_snap   = isfield(p, 'coast_snap_to_axis') && p.coast_snap_to_axis;
snap_dist = 15;
if isfield(p, 'coast_snap_dist'), snap_dist = p.coast_snap_dist; end

% Continuity check parameters
cont_win = 20;
cont_dev = 12;
if isfield(p, 'continuity_window'),  cont_win = p.continuity_window;  end
if isfield(p, 'continuity_max_dev'), cont_dev = p.continuity_max_dev; end
p1_bsens_max = 5;
if isfield(p, 'p1_bsens_max_dist'), p1_bsens_max = p.p1_bsens_max_dist; end
% P1 skeleton<->B_sensitive cross-check master toggle. Absent field =>
% enabled (preserves current behaviour). When false, P1 trusts the
% skeleton and commits directly (see guard in the P1 block below).
do_skel_xcheck = ~isfield(p, 'skeleton_crosscheck_enabled') || p.skeleton_crosscheck_enabled;
slope_win = 8;
slope_min = 3;
if isfield(p, 'slope_window'),     slope_win = p.slope_window;     end
if isfield(p, 'slope_min_points'), slope_min = p.slope_min_points; end

% B_sensitive consistency check parameters — used whenever a fallback
% source (skeleton/B_trace/gray_norm) provides a candidate.
% If B_sensitive has pixels in nearby columns, the candidate must be
% consistent with them. If not, the candidate is axis debris.
bsens_consist_hw   = 3;   % columns to check on each side
bsens_consist_tol  = 15;  % max distance (px) from nearest B_sensitive pixel
if isfield(p, 'bsens_consist_hw'),  bsens_consist_hw  = p.bsens_consist_hw;  end
if isfield(p, 'bsens_consist_tol'), bsens_consist_tol = p.bsens_consist_tol; end

% B_sensitive extended search radius — for detecting sharp spikes.
% When a B_sensitive candidate is beyond search_radius but within
% bsens_extended_radius, it's accepted if confirmed by lookahead.
bsens_ext_radius = 80;
bsens_ext_confirm = 3;  % lookahead columns to confirm far candidate
bsens_ext_need   = 2;   % need this many of lookahead to have support
if isfield(p, 'bsens_extended_radius'), bsens_ext_radius  = p.bsens_extended_radius; end
if isfield(p, 'bsens_ext_confirm'),     bsens_ext_confirm = p.bsens_ext_confirm;     end
if isfield(p, 'bsens_ext_need'),        bsens_ext_need    = p.bsens_ext_need;        end

for col = first_col:last_col

    % Current x-axis y for this column
    ax_y = xaxis_y(col);

    % Compute predicted_y from recent trace slope
    if trace_idx >= slope_min
        win = min(trace_idx, slope_win);
        rc = trace_cols(trace_idx-win+1:trace_idx);
        rr = trace_rows(trace_idx-win+1:trace_idx);
        xbar = mean(rc); ybar = mean(rr);
        dx_sl = rc - xbar;
        sl = sum(dx_sl .* (rr - ybar)) / max(sum(dx_sl.^2), 1e-6);
        predicted_y = round(ybar + sl * (col - xbar));
        predicted_y = max(1, min(nRows, predicted_y));
        % Clamp to search_radius of last_known_y — prevents cascade on
        % sharp turns where the slope extrapolates far from the pencil
        predicted_y = max(last_known_y - search_radius, min(last_known_y + search_radius, predicted_y));
    else
        predicted_y = last_known_y;
    end

    skel_rows = find(filtered(:, col));

    % --- Priority 1: Skeleton pixel, validated against gray_raw ---
    if ~isempty(skel_rows)
        [~, best_idx] = min(abs(skel_rows - predicted_y));
        candidate_y = skel_rows(best_idx);

        local_min = double(min(min(gray_raw(max(1, candidate_y - p.ink_val_vert):min(nRows, candidate_y + p.ink_val_vert), max(1, col - p.ink_val_horiz):min(nCols, col + p.ink_val_horiz)))));
        bg_median = double(median(gray_raw(max(1, candidate_y - p.ink_val_bg_radius):min(nRows, candidate_y + p.ink_val_bg_radius), col)));

        if (bg_median - local_min) >= darkness_threshold
            % Cross-check master toggle: when disabled, trust the ink-
            % validated skeleton and commit the candidate directly (mirrors
            % the "no B_sensitive nearby" acceptance below). Default enabled
            % => this block is skipped and the cross-check below runs
            % byte-for-byte unchanged.
            if ~do_skel_xcheck
                if do_floor && ~isnan(ax_y)
                    candidate_y = max(candidate_y, round(ax_y));
                end
                trace_idx = trace_idx + 1;
                trace_cols(trace_idx) = col; trace_rows(trace_idx) = candidate_y;
                priority_log(col) = 1;
                last_known_y = candidate_y; gap_count = 0;
                continue;
            end
            % B_sensitive cross-check: if B_sensitive has pixels in this
            % column (within search_radius), they must agree with the
            % skeleton. If B_sensitive says pencil is elsewhere, the
            % skeleton is likely on grid debris. If B_sensitive has NO
            % pixels, trust the skeleton (B_sensitive just isn't sensitive
            % enough there).
            bsens_strip = B_sensitive(max(1, last_known_y - search_radius):min(nRows, last_known_y + search_radius), col);
            bsens_rows = find(bsens_strip) + max(1, last_known_y - search_radius) - 1;
            if ~isempty(bsens_rows)
                [bsens_dist, ~] = min(abs(bsens_rows - candidate_y));
                if bsens_dist > p1_bsens_max
                    % B_sensitive sees pencil elsewhere — reject skeleton
                    % (fall through to P2+)
                else
                    % B_sensitive agrees — snap to B_sensitive position
                    % (skeleton confirms ink, B_sensitive pinpoints it
                    %  without grid debris bias)
                    [~, bsens_best] = min(abs(bsens_rows - predicted_y));
                    candidate_y = bsens_rows(bsens_best);
                    if do_floor && ~isnan(ax_y)
                        candidate_y = max(candidate_y, round(ax_y));
                    end
                    trace_idx = trace_idx + 1;
                    trace_cols(trace_idx) = col; trace_rows(trace_idx) = candidate_y;
                    priority_log(col) = 1;
                    last_known_y = candidate_y; gap_count = 0;
                    continue;
                end
            else
                % B_sensitive has nothing at this column — check nearby
                % columns before trusting skeleton (could be axis debris).
                bsens_nearby = [];
                for nc = max(1, col-bsens_consist_hw) : min(nCols, col+bsens_consist_hw)
                    if nc == col, continue; end  % already checked
                    bs_nc = find(B_sensitive(max(1,last_known_y-search_radius):min(nRows,last_known_y+search_radius), nc));
                    if ~isempty(bs_nc)
                        bsens_nearby = [bsens_nearby; bs_nc + max(1,last_known_y-search_radius) - 1]; %#ok<AGROW>
                    end
                end
                if ~isempty(bsens_nearby)
                    [bc_dist, ~] = min(abs(bsens_nearby - candidate_y));
                    if bc_dist > bsens_consist_tol
                        % Skeleton contradicts nearby B_sensitive — reject
                        % (fall through to P2+)
                    else
                        % Consistent — accept skeleton
                        if do_floor && ~isnan(ax_y)
                            candidate_y = max(candidate_y, round(ax_y));
                        end
                        trace_idx = trace_idx + 1;
                        trace_cols(trace_idx) = col; trace_rows(trace_idx) = candidate_y;
                        priority_log(col) = 1;
                        last_known_y = candidate_y; gap_count = 0;
                        continue;
                    end
                else
                    % No B_sensitive anywhere nearby — genuinely sparse,
                    % trust skeleton as last resort
                    if do_floor && ~isnan(ax_y)
                        candidate_y = max(candidate_y, round(ax_y));
                    end
                    trace_idx = trace_idx + 1;
                    trace_cols(trace_idx) = col; trace_rows(trace_idx) = candidate_y;
                    priority_log(col) = 1;
                    last_known_y = candidate_y; gap_count = 0;
                    continue;
                end
            end
        end
    end

    % --- Priority 2: 2D box search in B_sensitive ---
    % Uses extended search radius to catch sharp spikes. Far candidates
    % (beyond search_radius) require lookahead confirmation.
    % VERTICAL STROKE OVERRIDE: if B_sensitive has a tall connected run
    % in this column, the far end is preferred over the near end (the
    % pencil drew a vertical stroke and the trace should jump to the
    % far end rather than staying near the baseline).
    if gap_count < max_gap_width
        x_lo = max(1, col - p.box_behind);
        x_hi = min(nCols, col + p.box_ahead);
        y_lo = max(1, last_known_y - bsens_ext_radius);
        y_hi = min(nRows, last_known_y + bsens_ext_radius);

        box_region = B_sensitive(y_lo:y_hi, x_lo:x_hi);
        [br, bc] = find(box_region);

        if ~isempty(br)
            found_rows = br + y_lo - 1;
            found_cols = bc + x_lo - 1;

            dists = sqrt(double(found_rows - predicted_y).^2 + ...
                         double(found_cols - col).^2);
            [~, best_idx] = min(dists);
            chosen_y = found_rows(best_idx);

            % --- Vertical stroke override ---
            % Check if B_sensitive in this column has a tall connected
            % run. If yes, the pencil drew vertically — pick the far end
            % if it has continuation support.
            vs_override = false;
            bs_col_px = find(B_sensitive(:, col));
            if ~isempty(bs_col_px) && length(bs_col_px) > 1
                % Find connected runs (allow small gaps for dashed pencil)
                vs_gap = 3;
                vs_gaps = diff(bs_col_px);
                vs_breaks = find(vs_gaps > vs_gap);
                vs_starts = [1; vs_breaks + 1];
                vs_ends   = [vs_breaks; length(bs_col_px)];
                for vri = 1:length(vs_starts)
                    vr_lo = bs_col_px(vs_starts(vri));
                    vr_hi = bs_col_px(vs_ends(vri));
                    vr_height = vr_hi - vr_lo;
                    if vr_height >= 50  % tall run = vertical stroke
                        % Determine far end
                        if abs(last_known_y - vr_lo) > abs(last_known_y - vr_hi)
                            vs_far = vr_lo;
                        else
                            vs_far = vr_hi;
                        end
                        % Only override if far end is actually far
                        if abs(vs_far - last_known_y) > search_radius
                            % Check: does far end have B_sensitive support ahead?
                            vs_la_ok = 0;
                            for vs_la = col+1 : min(nCols, col + 5)
                                vs_la_lo = max(1, vs_far - 15);
                                vs_la_hi = min(nRows, vs_far + 15);
                                if any(B_sensitive(vs_la_lo:vs_la_hi, vs_la))
                                    vs_la_ok = vs_la_ok + 1;
                                end
                            end
                            if vs_la_ok >= 2
                                chosen_y = vs_far;
                                vs_override = true;
                            end
                        end
                        break;  % only check the tallest relevant run
                    end
                end
            end

            % If NOT a stroke override, validate far candidates normally
            p2_accept = true;
            if ~vs_override && abs(chosen_y - last_known_y) > search_radius
                % Near end of graph: relax lookahead need
                ext_need_here = bsens_ext_need;
                if (last_col - col) < bsens_ext_confirm
                    ext_need_here = max(1, last_col - col);
                end
                % (a) Lookahead confirmation
                la_ok = 0;
                for la = col+1 : min(nCols, col + bsens_ext_confirm)
                    la_lo = max(1, chosen_y - 10);
                    la_hi = min(nRows, chosen_y + 10);
                    if any(B_sensitive(la_lo:la_hi, la))
                        la_ok = la_ok + 1;
                    end
                end
                if la_ok >= ext_need_here
                    % confirmed by lookahead
                else
                    % (b) Cross-binary agreement: B_trace sees it too?
                    bt_lo = max(1, chosen_y - 10);
                    bt_hi = min(nRows, chosen_y + 10);
                    if any(B_trace(bt_lo:bt_hi, col))
                        % B_sensitive + B_trace agree — strong evidence
                    else
                        p2_accept = false;  % neither confirmed
                    end
                end
            end

            if p2_accept
                % Latch guard with ink bypass
                if do_latch && ~isnan(ax_y)
                    dist_cand = abs(chosen_y - ax_y);
                    dist_prev = abs(last_known_y - ax_y);
                    if dist_cand < p.xaxis_latch_dist && (dist_prev - dist_cand) > p.xaxis_latch_jump
                        has_ink = false;
                        if do_ink_bp
                            cy_s = max(1, min(nRows, chosen_y));
                            cand_val = double(gray_clean(cy_s, col));
                            bg_strip = double(gray_clean(max(1,cy_s-p.ink_val_bg_radius):min(nRows,cy_s+p.ink_val_bg_radius), col));
                            has_ink = (median(bg_strip) - cand_val) >= darkness_threshold;
                        end
                        if ~has_ink
                            chosen_y = round(ax_y + p.xaxis_coast_margin);
                        end
                    end
                end

                % Hard floor
                if do_floor && ~isnan(ax_y)
                    chosen_y = max(chosen_y, round(ax_y));
                end

                trace_idx = trace_idx + 1;
                trace_cols(trace_idx) = col;
                trace_rows(trace_idx) = chosen_y;
                priority_log(col) = 2;
                last_known_y = chosen_y;
                gap_count = 0;
                continue;
            end
        end
    end

    % --- Priority 3: Column search (B_sensitive first, B_trace fallback) ---
    % B_sensitive uses extended radius (catches spikes). Far candidates
    % require lookahead. B_trace fallback uses normal search_radius.
    if gap_count < max_gap_width
        % 3a: Try B_sensitive with extended radius
        p3_rows = [];
        p3_from_bsens = false;
        y_lo_ext = max(1, last_known_y - bsens_ext_radius);
        y_hi_ext = min(nRows, last_known_y + bsens_ext_radius);
        bsens_strip = B_sensitive(y_lo_ext:y_hi_ext, col);
        bsens_rows_p3 = find(bsens_strip) + y_lo_ext - 1;
        if ~isempty(bsens_rows_p3)
            [~, bs_best] = min(abs(bsens_rows_p3 - predicted_y));
            bs_candidate = bsens_rows_p3(bs_best);

            % --- Vertical stroke override (same as P2) ---
            p3_vs_override = false;
            bs_col_px_p3 = find(B_sensitive(:, col));
            if ~isempty(bs_col_px_p3) && length(bs_col_px_p3) > 1
                vs_gaps_p3 = diff(bs_col_px_p3);
                vs_breaks_p3 = find(vs_gaps_p3 > 3);
                vs_starts_p3 = [1; vs_breaks_p3 + 1];
                vs_ends_p3   = [vs_breaks_p3; length(bs_col_px_p3)];
                for vri = 1:length(vs_starts_p3)
                    vr_lo = bs_col_px_p3(vs_starts_p3(vri));
                    vr_hi = bs_col_px_p3(vs_ends_p3(vri));
                    if (vr_hi - vr_lo) >= 50
                        if abs(last_known_y - vr_lo) > abs(last_known_y - vr_hi)
                            vs_far_p3 = vr_lo;
                        else
                            vs_far_p3 = vr_hi;
                        end
                        if abs(vs_far_p3 - last_known_y) > search_radius
                            vs_la_p3 = 0;
                            for vs_la = col+1 : min(nCols, col + 5)
                                vs_la_lo = max(1, vs_far_p3 - 15);
                                vs_la_hi = min(nRows, vs_far_p3 + 15);
                                if any(B_sensitive(vs_la_lo:vs_la_hi, vs_la))
                                    vs_la_p3 = vs_la_p3 + 1;
                                end
                            end
                            if vs_la_p3 >= 2
                                bs_candidate = vs_far_p3;
                                p3_vs_override = true;
                            end
                        end
                        break;
                    end
                end
            end

            % Far candidate: validate via lookahead OR cross-binary
            % (skip validation if vertical stroke override already confirmed)
            p3a_ok = true;
            if ~p3_vs_override && abs(bs_candidate - last_known_y) > search_radius
                la_ok = 0;
                for la = col+1 : min(nCols, col + bsens_ext_confirm)
                    la_lo = max(1, bs_candidate - 10);
                    la_hi = min(nRows, bs_candidate + 10);
                    if any(B_sensitive(la_lo:la_hi, la))
                        la_ok = la_ok + 1;
                    end
                end
                if la_ok >= bsens_ext_need
                    % confirmed by lookahead
                else
                    % Cross-binary: B_trace agrees?
                    bt_lo = max(1, bs_candidate - 10);
                    bt_hi = min(nRows, bs_candidate + 10);
                    if any(B_trace(bt_lo:bt_hi, col))
                        % B_sensitive + B_trace agree
                    else
                        p3a_ok = false;
                    end
                end
            end
            if p3a_ok
                p3_rows = bsens_rows_p3;
                p3_from_bsens = true;
            end
        end

        if isempty(p3_rows)
            % 3b: Fall back to B_trace (normal search_radius, not extended)
            y_lo_bt = max(1, last_known_y - search_radius);
            y_hi_bt = min(nRows, last_known_y + search_radius);
            btrace_strip = B_trace(y_lo_bt:y_hi_bt, col);
            btrace_rows_p3 = find(btrace_strip) + y_lo_bt - 1;
            if ~isempty(btrace_rows_p3)
                % Check if B_trace candidate is consistent with nearby B_sensitive
                [~, bt_best] = min(abs(btrace_rows_p3 - last_known_y));
                bt_candidate = btrace_rows_p3(bt_best);
                bt_ok = true;
                bsens_nearby_p3 = [];
                for nc = max(1, col-bsens_consist_hw) : min(nCols, col+bsens_consist_hw)
                    if nc == col, continue; end
                    bs_nc = find(B_sensitive(y_lo_bt:y_hi_bt, nc));
                    if ~isempty(bs_nc)
                        bsens_nearby_p3 = [bsens_nearby_p3; bs_nc + y_lo_bt - 1]; %#ok<AGROW>
                    end
                end
                if ~isempty(bsens_nearby_p3)
                    [bc_dist, ~] = min(abs(bsens_nearby_p3 - bt_candidate));
                    if bc_dist > bsens_consist_tol
                        bt_ok = false;  % contradicts nearby B_sensitive — debris
                    end
                end
                if bt_ok
                    p3_rows = btrace_rows_p3;
                end
            end
        end

        if ~isempty(p3_rows)
            [~, best_idx] = min(abs(p3_rows - last_known_y));
            chosen_y = p3_rows(best_idx);

            % Continuity check — only for B_trace fallback candidates.
            % B_sensitive candidates are trusted (sharp spikes are real).
            skip_p3 = false;
            if ~p3_from_bsens && trace_idx >= cont_win
                running_avg = mean(trace_rows(trace_idx-cont_win+1:trace_idx));
                if abs(chosen_y - running_avg) > cont_dev
                    skip_p3 = true;
                end
            end

            if ~skip_p3
                % Hard floor
                if do_floor && ~isnan(ax_y)
                    chosen_y = max(chosen_y, round(ax_y));
                end

                trace_idx = trace_idx + 1;
                trace_cols(trace_idx) = col;
                trace_rows(trace_idx) = chosen_y;
                priority_log(col) = 3;
                last_known_y = chosen_y;
                gap_count = 0;
                continue;
            end
        end
    end

    % --- Priority 4: Vertical bridge scan ---
    % When there's a gap in all binaries, search a wide vertical band
    % to find where the pencil continues.
    % Strategy: B_sensitive first (least grid debris), then B_trace,
    % then gray_norm darkness search. Lookahead validates the target.
    % P4 fires whenever there's a sufficient gap. No near-axis suppression —
    % P4's own validation (B_sensitive first, lookahead, consistency) is
    % sufficient to prevent false bridges. Suppressing P4 near the axis
    % caused the tracer to miss sharp turns away from the baseline.
    if gap_count >= p.vert_bridge_gap_trigger && gap_count < max_gap_width
        y_lo = max(1, last_known_y - p.vert_bridge_range);
        y_hi = min(nRows, last_known_y + p.vert_bridge_range);
        x_lo = max(1, col - p.vert_bridge_horiz);
        x_hi = min(nCols, col + p.vert_bridge_horiz);

        bridge_y = [];

        % Collect nearby B_sensitive pixels once (used by 4b and 4c)
        bsens_nearby_p4 = [];
        for nc = max(1, col-bsens_consist_hw) : min(nCols, col+bsens_consist_hw)
            bs_nc = find(B_sensitive(:, nc));
            if ~isempty(bs_nc)
                bsens_nearby_p4 = [bsens_nearby_p4; bs_nc]; %#ok<AGROW>
            end
        end

        % 4a: Try B_sensitive first — least grid debris
        bsens_patch = B_sensitive(y_lo:y_hi, x_lo:x_hi);
        bsens_rows_p4 = find(any(bsens_patch, 2));
        if ~isempty(bsens_rows_p4)
            abs_rows = bsens_rows_p4 + y_lo - 1;
            [~, best_idx] = min(abs(abs_rows - last_known_y));
            bridge_y = abs_rows(best_idx);
        end

        % 4b: Fall back to B_trace if B_sensitive had nothing —
        %     but only if consistent with nearby B_sensitive
        if isempty(bridge_y)
            btrace_patch = B_trace(y_lo:y_hi, x_lo:x_hi);
            btrace_rows_p4 = find(any(btrace_patch, 2));
            if ~isempty(btrace_rows_p4)
                abs_rows = btrace_rows_p4 + y_lo - 1;
                [~, best_idx] = min(abs(abs_rows - last_known_y));
                bt_bridge = abs_rows(best_idx);
                if ~isempty(bsens_nearby_p4)
                    [bc_dist, ~] = min(abs(bsens_nearby_p4 - bt_bridge));
                    if bc_dist <= bsens_consist_tol
                        bridge_y = bt_bridge;  % consistent — accept
                    end
                    % else: contradicts B_sensitive — reject
                else
                    bridge_y = bt_bridge;  % no B_sensitive info — accept fallback
                end
            end
        end

        % 4c: Fall back to gray_norm darkness if both binaries had nothing —
        %     same consistency check
        if isempty(bridge_y)
            patch = gray_norm(y_lo:y_hi, x_lo:x_hi);
            [darkest_val, darkest_lin_idx] = min(patch(:));
            if darkest_val < p.norm_threshold
                [dy_p, ~] = ind2sub(size(patch), darkest_lin_idx);
                gn_bridge = dy_p + y_lo - 1;
                % Consistency check
                if ~isempty(bsens_nearby_p4)
                    [bc_dist, ~] = min(abs(bsens_nearby_p4 - gn_bridge));
                    if bc_dist <= bsens_consist_tol
                        bridge_y = gn_bridge;
                    end
                else
                    bridge_y = gn_bridge;
                end
            end
        end

        % Lookahead validation: verify bridge target has support.
        % Accept if ANY of:
        %   (a) B_sensitive confirms in >= 2 lookahead columns
        %   (b) B_trace fills in when B_sensitive is absent
        %   (c) Cross-binary: both B_sensitive AND B_trace see the target
        %       at the current column (strong evidence, no lookahead needed)
        if ~isempty(bridge_y)
            % (c) Cross-binary agreement at current column?
            cb_lo = max(1, bridge_y - 10);
            cb_hi = min(nRows, bridge_y + 10);
            cross_binary = any(B_sensitive(cb_lo:cb_hi, col)) && ...
                           any(B_trace(cb_lo:cb_hi, col));

            if ~cross_binary
                % (a)/(b) Lookahead validation
                la_range = 5;
                la_need  = 2;
                if isfield(p, 'bridge_lookahead'),         la_range = p.bridge_lookahead;         end
                if isfield(p, 'bridge_lookahead_confirm'),  la_need  = p.bridge_lookahead_confirm;  end

                % Near the end of the graph, relax lookahead requirement —
                % there simply aren't enough columns left to confirm.
                cols_remaining = last_col - col;
                if cols_remaining < la_range
                    la_need = max(1, min(la_need, cols_remaining));
                end

                la_hw = search_radius;
                la_bsens = 0;
                la_btrace = 0;
                for la_col = col+1 : min(nCols, col + la_range)
                    la_lo = max(1, bridge_y - la_hw);
                    la_hi = min(nRows, bridge_y + la_hw);
                    if any(B_sensitive(la_lo:la_hi, la_col))
                        la_bsens = la_bsens + 1;
                    elseif any(B_trace(la_lo:la_hi, la_col))
                        la_btrace = la_btrace + 1;
                    end
                end
                if la_bsens >= la_need
                    % Good — B_sensitive confirms
                elseif la_bsens == 0 && (la_bsens + la_btrace) >= la_need
                    % B_sensitive absent, B_trace fills in — accept
                else
                    bridge_y = [];  % insufficient support
                end
            end
            % If cross_binary was true, bridge_y is accepted as-is
        end

        if ~isempty(bridge_y)
            % Hard floor on bridge target
            if do_floor && ~isnan(ax_y)
                bridge_y = max(bridge_y, round(ax_y));
            end
            last_known_y = bridge_y;
            gap_count = 0;
            priority_log(col) = 4;
        end
    end

    % --- Priority 5: Horizontal coast ---
    gap_count = gap_count + 1;
    if do_coast && gap_count <= max_gap_width
        coast_y = last_known_y;
        % Near-axis snap: if close to x-axis, coast ON the axis (y ≈ 0)
        if do_snap && ~isnan(ax_y) && abs(last_known_y - ax_y) < snap_dist
            coast_y = round(ax_y);
        end
        % Hard floor on coast
        if do_floor && ~isnan(ax_y)
            coast_y = max(coast_y, round(ax_y));
        end
        trace_idx = trace_idx + 1;
        trace_cols(trace_idx) = col;
        trace_rows(trace_idx) = coast_y;
        priority_log(col) = 5;
        last_known_y = coast_y;
    end
end

% Trim preallocated arrays to actual size
trace_cols = trace_cols(1:trace_idx);
trace_rows = trace_rows(1:trace_idx);

end
