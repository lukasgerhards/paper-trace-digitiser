function [trace_cols, trace_rows] = postprocess_trace(trace_cols, trace_rows, pp, ax, p)
% POSTPROCESS_TRACE  Refine the raw tracer output with the correction passes.
%
%   Stage 4 of the digitiser: refine the raw tracer output with a sequence
%   of correction passes, boundary clamps, and tail extension.
%
%   Passes (in order, unchanged): B_sensitive snap, vertical-stroke,
%   backward-trace, missed-bump recovery, sparse horizontal bridge,
%   peak sharpening, ceiling/left clamps, grid-aware support audit,
%   end-of-graph drop, horizontal tail extension.
%
%   INPUTS
%     trace_cols, trace_rows  raw 1xN trace from trace_line (pixel frame).
%     pp   struct with the axis-erased binaries: .B_trace, .B_sensitive.
%     ax   axis/geometry bundle: .xaxis_y, .nRows, .nCols, .origo,
%          .yaxis_top_row, .yaxis_col_origin, .do_floor, .xaxis_end_col.
%     p    tracer parameter struct.
%
%   OUTPUT
%     trace_cols, trace_rows  corrected trace (may be longer/shorter than in).
%
%   EDGE CASES
%     - Each pass is gated on its own p.pp_* toggle and a minimum length.
%     - do_floor clamps rewritten rows to the x-axis when enabled.

% --- Unpack the bundles into the locals the stage body uses. ---
B_trace     = pp.B_trace;
B_sensitive = pp.B_sensitive;
xaxis_y          = ax.xaxis_y;
nRows            = ax.nRows;
nCols            = ax.nCols;
origo            = ax.origo;
yaxis_top_row    = ax.yaxis_top_row;
yaxis_col_origin = ax.yaxis_col_origin;
do_floor         = ax.do_floor;
xaxis_end_col    = ax.xaxis_end_col;

% =========================================================================
%  POST-PROCESSING: SNAP TRACE TO B_TRACE
% =========================================================================
% Walk the trace and nudge each point toward the nearest B_trace pixel
% in the same column.  B_trace is grid-suppressed, so this refines the
% trace to the actual pencil position without risk of grid hallucination.
% Only nudges within pp_max_dist; leaves the point unchanged if B_trace
% has nothing nearby.

pp_max_dist = 12;  % max px to nudge a trace point
if isfield(p, 'pp_snap_max_dist'), pp_max_dist = p.pp_snap_max_dist; end

for idx = 1:length(trace_cols)
    tc = trace_cols(idx);
    tr = trace_rows(idx);
    new_y = [];

    % Try B_sensitive first (cleaner, no grid debris)
    bs_col = find(B_sensitive(:, tc));
    if ~isempty(bs_col)
        [min_d, best] = min(abs(bs_col - tr));
        if min_d > 0 && min_d <= pp_max_dist
            new_y = bs_col(best);
        end
    end

    % B_trace is NOT used in the snap pass — too much grid debris risk.
    % Only B_sensitive is trusted for post-processing nudges.

    if ~isempty(new_y)
        % Respect hard floor
        if do_floor && tc <= length(xaxis_y) && ~isnan(xaxis_y(tc))
            new_y = max(new_y, round(xaxis_y(tc)));
        end
        trace_rows(idx) = new_y;
    end
end

% =========================================================================
%  POST-PROCESSING: VERTICAL STROKE DETECTION
% =========================================================================
% When people draw boxy/rectangular shapes, the left-to-right tracer
% gradually descends along vertical pencil strokes instead of making a
% sharp transition. This pass detects vertical strokes in B_sensitive and
% snaps the trace to the far end — where the pencil is actually heading.
%
% Algorithm:
%   1. At each trace point, find the connected run of B_sensitive pixels
%      in that column that touches the trace position.
%   2. If the run is tall (>= min_stroke_height), it's a vertical stroke.
%   3. Determine the far end (the end away from where the trace came from).
%   4. Validate: does the trace converge toward far_end within the next
%      N columns? (continuation check — rejects axis debris)
%   5. Validate: was the trace stable before this point? (not already
%      mid-transition from a previous correction)
%   6. If valid, snap trace to far_end and rewrite the gradual-descent
%      columns between the first detection and convergence.

pp_vstroke = true;
if isfield(p, 'pp_vert_stroke'), pp_vstroke = p.pp_vert_stroke; end

if pp_vstroke && length(trace_cols) > 10
    vs_min_height   = 30;   % min connected run height (px) to count as vertical stroke
    vs_lookahead    = 12;   % columns to check for trace convergence toward far_end
    vs_converge_tol = 15;   % trace must be within this of far_end to count as converged
    vs_stable_win   = 5;    % columns before: trace must be stable (low variance)
    vs_stable_tol   = 8;    % max y-range in stable window
    vs_connect_gap  = 3;    % max gap in B_sensitive run to still count as connected
    if isfield(p, 'pp_vs_min_height'),   vs_min_height   = p.pp_vs_min_height;   end
    if isfield(p, 'pp_vs_lookahead'),    vs_lookahead    = p.pp_vs_lookahead;    end
    if isfield(p, 'pp_vs_converge_tol'), vs_converge_tol = p.pp_vs_converge_tol; end
    if isfield(p, 'pp_vs_stable_win'),   vs_stable_win   = p.pp_vs_stable_win;   end
    if isfield(p, 'pp_vs_stable_tol'),   vs_stable_tol   = p.pp_vs_stable_tol;   end
    if isfield(p, 'pp_vs_connect_gap'),  vs_connect_gap  = p.pp_vs_connect_gap;  end

    n_pts = length(trace_cols);
    corrected = false(1, n_pts);  % prevent overlapping corrections

    for idx = vs_stable_win+1 : n_pts - vs_lookahead

        if corrected(idx), continue; end

        tc = trace_cols(idx);
        tr = trace_rows(idx);

        % --- Step 1: Find connected run of B_sensitive in this column ---
        bs_pixels = find(B_sensitive(:, tc));
        if isempty(bs_pixels), continue; end

        % Find the connected component that includes or is nearest to tr.
        % Allow small gaps (vs_connect_gap) to handle dashed pencil marks.
        % Build runs: groups of pixels separated by > vs_connect_gap
        gaps = diff(bs_pixels);
        breaks = find(gaps > vs_connect_gap);
        run_starts = [1; breaks + 1];
        run_ends   = [breaks; length(bs_pixels)];

        % Find which run contains or is nearest to tr
        best_run = 0;
        best_dist = Inf;
        for ri = 1:length(run_starts)
            r_lo = bs_pixels(run_starts(ri));
            r_hi = bs_pixels(run_ends(ri));
            if tr >= r_lo && tr <= r_hi
                best_run = ri;
                best_dist = 0;
                break;
            end
            d = min(abs(tr - r_lo), abs(tr - r_hi));
            if d < best_dist
                best_dist = d;
                best_run = ri;
            end
        end

        if best_run == 0 || best_dist > 5, continue; end

        run_lo = bs_pixels(run_starts(best_run));
        run_hi = bs_pixels(run_ends(best_run));
        run_height = run_hi - run_lo;

        if run_height < vs_min_height, continue; end

        % --- Step 2: Determine far end ---
        % The trace is coming from one end; the far end is the other.
        dist_to_lo = abs(tr - run_lo);
        dist_to_hi = abs(tr - run_hi);
        if dist_to_lo > dist_to_hi
            far_end = run_lo;   % trace is near bottom, far end is top
        else
            far_end = run_hi;   % trace is near top, far end is bottom
        end

        % Skip if trace is already near the far end (no correction needed)
        if abs(tr - far_end) < vs_min_height, continue; end

        % --- Step 3: Validate — was trace stable before? ---
        pre_rows = trace_rows(idx-vs_stable_win:idx-1);
        if range(pre_rows) > vs_stable_tol, continue; end
        stable_y = mean(pre_rows);

        % Confirm trace was near the near end, not mid-transition
        near_end = run_lo + run_hi - far_end;  % the other end
        if abs(stable_y - near_end) > vs_stable_tol, continue; end

        % --- Step 4: Validate — does trace converge OR B_sensitive support? ---
        % Option A: trace converges to far_end (original check)
        converge_idx = 0;
        for la = idx+1 : min(n_pts, idx + vs_lookahead)
            if abs(trace_rows(la) - far_end) <= vs_converge_tol
                converge_idx = la;
                break;
            end
        end

        % Option B: B_sensitive directly supports far_end in upcoming columns
        % (handles case where P2 kept trace flat, so convergence never happens)
        bsens_direct_ok = false;
        if converge_idx == 0
            bs_direct_count = 0;
            for la = idx+1 : min(n_pts, idx + vs_lookahead)
                la_col = trace_cols(la);
                la_lo = max(1, far_end - vs_converge_tol);
                la_hi = min(nRows, far_end + vs_converge_tol);
                if any(B_sensitive(la_lo:la_hi, la_col))
                    bs_direct_count = bs_direct_count + 1;
                end
            end
            if bs_direct_count >= 3
                bsens_direct_ok = true;
                % Set converge_idx to a few columns ahead for the rewrite
                converge_idx = min(n_pts, idx + 3);
            end
        end

        if converge_idx == 0, continue; end

        % --- Step 5: Also check B_sensitive continuation at far_end ---
        % The far_end must have B_sensitive support in at least 2 of the
        % next columns after convergence, confirming it's real pencil.
        if ~bsens_direct_ok
            la_support = 0;
            for la = converge_idx : min(n_pts, converge_idx + 4)
                la_col = trace_cols(la);
                la_lo = max(1, far_end - vs_converge_tol);
                la_hi = min(nRows, far_end + vs_converge_tol);
                if any(B_sensitive(la_lo:la_hi, la_col))
                    la_support = la_support + 1;
                end
            end
            if la_support < 2, continue; end
        end
        % (If bsens_direct_ok, we already confirmed B_sensitive support above)

        % --- Step 6: Apply correction ---
        % Rewrite from current idx to converge_idx: sharp jump to far_end.
        % The trace should stay at stable_y until this column, then jump.
        % We make the transition at this exact column (where the vertical
        % stroke is) rather than spreading it across multiple columns.
        for ci = idx : converge_idx
            new_row = far_end;
            if do_floor && trace_cols(ci) <= length(xaxis_y)
                ax_here = xaxis_y(trace_cols(ci));
                if ~isnan(ax_here)
                    new_row = max(new_row, round(ax_here));
                end
            end
            trace_rows(ci) = new_row;
            corrected(ci) = true;
        end
    end
end

% =========================================================================
%  POST-PROCESSING: BACKWARD TRACE FROM TRANSITIONS
% =========================================================================
% When the pencil drops/rises slightly backwards on the x-axis, the
% left-to-right tracer overshoots on the old level (or axis debris) and
% only jumps to the correct position later. This pass finds those
% transitions and traces B_sensitive BACKWARDS from the new position to
% find where the pencil actually went — then rewrites the trace.
%
% Algorithm:
%   1. Find transitions where trace_rows changes by >= bt_min_jump.
%   2. From the post-jump position, walk backwards column-by-column
%      through B_sensitive, following connected pixels.
%   3. At each column, pick the B_sensitive pixel nearest to the
%      tracked y (starting from post_y). "Connected" = within bt_connect_tol.
%   4. Stop when no connected B_sensitive pixel is found.
%   5. Rewrite the trace from the earliest found column to the jump point
%      with the backward-traced y-values.

pp_backtrace = true;
if isfield(p, 'pp_backtrace'), pp_backtrace = p.pp_backtrace; end

if pp_backtrace && length(trace_cols) > 5
    bt_min_jump    = 20;   % min |dy| to detect a transition
    bt_max_cols    = 25;   % max columns to trace backwards
    bt_connect_tol = 8;    % max vertical distance between consecutive pixels
    if isfield(p, 'pp_bt_min_jump'),    bt_min_jump    = p.pp_bt_min_jump;    end
    if isfield(p, 'pp_bt_max_cols'),    bt_max_cols    = p.pp_bt_max_cols;    end
    if isfield(p, 'pp_bt_connect_tol'), bt_connect_tol = p.pp_bt_connect_tol; end

    n_pts = length(trace_cols);
    dy_bt = diff(trace_rows);
    jump_idx_bt = find(abs(dy_bt) >= bt_min_jump);

    for ji = 1:length(jump_idx_bt)
        jj = jump_idx_bt(ji);
        if jj < 2 || jj >= n_pts, continue; end

        post_y = trace_rows(jj + 1);  % the correct new position
        post_col = trace_cols(jj + 1);

        % Trace backwards from jj through B_sensitive
        tracked_y = post_y;
        back_cols = [];    % columns we found backward evidence
        back_rows = [];    % y-positions at those columns

        for bi = jj : -1 : max(1, jj - bt_max_cols + 1)
            bc = trace_cols(bi);

            % Find B_sensitive pixels in this column near tracked_y
            bs_lo = max(1, tracked_y - bt_connect_tol);
            bs_hi = min(nRows, tracked_y + bt_connect_tol);
            bs_px = find(B_sensitive(bs_lo:bs_hi, bc));

            if isempty(bs_px)
                break;  % no connected pixels — pencil doesn't reach here
            end

            bs_abs = bs_px + bs_lo - 1;
            [~, best] = min(abs(bs_abs - tracked_y));
            found_y = bs_abs(best);

            back_cols = [back_cols; bi];   %#ok<AGROW>
            back_rows = [back_rows; found_y]; %#ok<AGROW>
            tracked_y = found_y;  % follow the pencil path
        end

        % Need at least 3 backward-traced columns to be worth correcting
        if length(back_cols) < 3, continue; end

        % Verify that the backward trace actually differs from the
        % original trace (otherwise no correction needed)
        earliest_bi = back_cols(end);  % furthest back index
        orig_rows = trace_rows(earliest_bi:jj);
        back_rows_full = flipud(back_rows);  % flip to forward order

        % Check that at least some points differ meaningfully
        max_diff = max(abs(orig_rows(:) - back_rows_full(:)));
        if max_diff < bt_min_jump / 2, continue; end

        % Verify the backward trace doesn't violate B_sensitive ahead:
        % post_y should have continuation support
        la_ok = 0;
        for la = jj+1 : min(n_pts, jj+5)
            la_col = trace_cols(la);
            la_lo = max(1, post_y - 10);
            la_hi = min(nRows, post_y + 10);
            if any(B_sensitive(la_lo:la_hi, la_col))
                la_ok = la_ok + 1;
            end
        end
        if la_ok < 2, continue; end  % post-jump position not confirmed

        % Apply correction: rewrite trace from earliest to jj
        for ci = 1:length(back_cols)
            ri = back_cols(ci);
            new_row = back_rows(ci);
            if do_floor && trace_cols(ri) <= length(xaxis_y)
                ax_here = xaxis_y(trace_cols(ri));
                if ~isnan(ax_here)
                    new_row = max(new_row, round(ax_here));
                end
            end
            trace_rows(ri) = new_row;
        end
    end
end

% =========================================================================
%  POST-PROCESSING: MISSED BUMP RECOVERY
% =========================================================================
% Detects slim bumps (sharp spikes up or down) that the tracer completely
% bridged over. For each trace column, checks if B_sensitive has a tall
% connected run far from the trace. Groups consecutive such columns into
% bump candidates, validates them, and rewrites the trace to follow the
% actual B_sensitive peak.

pp_bump_recover = true;
if isfield(p, 'pp_bump_recover'), pp_bump_recover = p.pp_bump_recover; end

if pp_bump_recover && length(trace_cols) > 10
    bump_min_height  = 25;
    bump_max_width   = 25;
    bump_min_cols    = 2;
    bump_connect_gap = 3;
    bump_var_min     = 2;
    bump_already_tol = 0.4;
    if isfield(p, 'pp_bump_min_height'),  bump_min_height  = p.pp_bump_min_height;  end
    if isfield(p, 'pp_bump_max_width'),   bump_max_width   = p.pp_bump_max_width;   end
    if isfield(p, 'pp_bump_min_cols'),    bump_min_cols    = p.pp_bump_min_cols;    end
    if isfield(p, 'pp_bump_connect_gap'), bump_connect_gap = p.pp_bump_connect_gap; end
    if isfield(p, 'pp_bump_var_min'),     bump_var_min     = p.pp_bump_var_min;     end
    if isfield(p, 'pp_bump_already_tol'), bump_already_tol = p.pp_bump_already_tol; end

    n_pts = length(trace_cols);

    % --- Step 1: For each trace point, find the furthest B_sensitive
    %     pixel in a gap-tolerant connected run that includes the trace row.
    %     "Furthest" = largest absolute distance from trace_rows.
    far_peak  = nan(1, n_pts);   % row of furthest B_sensitive pixel
    far_dist  = zeros(1, n_pts); % signed distance from trace (neg=above, pos=below)

    for ti = 1:n_pts
        tc = trace_cols(ti);
        tr = trace_rows(ti);

        bs_px = find(B_sensitive(:, tc));
        if isempty(bs_px), continue; end

        % Build gap-tolerant connected runs
        gaps = diff(bs_px);
        breaks = find(gaps > bump_connect_gap);
        run_starts = [1; breaks + 1];
        run_ends   = [breaks; length(bs_px)];

        % Find the run that contains or is closest to the trace row
        best_run = 0;
        best_run_dist = Inf;
        for ri = 1:length(run_starts)
            r_lo = bs_px(run_starts(ri));
            r_hi = bs_px(run_ends(ri));
            if tr >= r_lo && tr <= r_hi
                best_run = ri;
                break;
            end
            % Distance from trace to this run
            d = min(abs(tr - r_lo), abs(tr - r_hi));
            if d < best_run_dist
                best_run_dist = d;
                best_run = ri;
            end
        end

        if best_run == 0, continue; end

        r_lo = bs_px(run_starts(best_run));
        r_hi = bs_px(run_ends(best_run));

        % The furthest point from the trace in this run
        dist_to_lo = tr - r_lo;  % positive = lo is above trace
        dist_to_hi = r_hi - tr;  % positive = hi is below trace

        if dist_to_lo > dist_to_hi
            % Peak is above (lower row number)
            far_peak(ti) = r_lo;
            far_dist(ti) = -(dist_to_lo);  % negative = above
        else
            % Peak is below (higher row number)
            far_peak(ti) = r_hi;
            far_dist(ti) = dist_to_hi;     % positive = below
        end
    end

    % --- Step 2: Find consecutive stretches where |far_dist| >= bump_min_height
    is_far = abs(far_dist) >= bump_min_height;

    % Group into contiguous runs
    bump_candidates = [];  % each row: [start_idx, end_idx]
    in_bump = false;
    bstart = 0;
    for ti = 1:n_pts
        if is_far(ti) && ~in_bump
            in_bump = true;
            bstart = ti;
        elseif ~is_far(ti) && in_bump
            in_bump = false;
            bump_candidates = [bump_candidates; bstart, ti-1]; %#ok<AGROW>
        end
    end
    if in_bump
        bump_candidates = [bump_candidates; bstart, n_pts]; %#ok<AGROW>
    end

    % --- Step 3-6: Validate and apply each bump candidate
    for bi = 1:size(bump_candidates, 1)
        bs = bump_candidates(bi, 1);
        be = bump_candidates(bi, 2);
        bw = be - bs + 1;

        % Width check
        if bw < bump_min_cols || bw > bump_max_width, continue; end

        % Check that peak rows vary (not flat grid debris)
        peak_rows = far_peak(bs:be);
        if range(peak_rows) < bump_var_min, continue; end

        % Check that prior post-processing hasn't already handled this
        trace_range = range(trace_rows(bs:be));
        bump_height = max(abs(far_dist(bs:be)));
        if trace_range > bump_already_tol * bump_height, continue; end

        % Find the apex: column with maximum |far_dist|
        [~, apex_local] = max(abs(far_dist(bs:be)));
        apex_idx = bs + apex_local - 1;
        apex_row = far_peak(apex_idx);

        % Support density check: at least 30% of bump columns must have
        % B_sensitive or B_trace pixels near the peak. Rejects debris
        % shoot-ups where the binary has almost no evidence. 30% is
        % lenient enough for slim backwards-drawn bumps (e.g., 2 of 5 cols).
        support_count = 0;
        for si = bs:be
            sc = trace_cols(si);
            sp = far_peak(si);
            if isnan(sp), continue; end
            sp_lo = max(1, sp - 8);
            sp_hi = min(nRows, sp + 8);
            if any(B_sensitive(sp_lo:sp_hi, sc))
                support_count = support_count + 1;
            end
        end
        if support_count < 0.3 * bw, continue; end

        % Validate: bump must connect back to trace level.
        % Check that B_sensitive at bump edges has pixels near the
        % trace baseline level.
        baseline_y = trace_rows(bs);  % trace level before bump
        connect_tol = 20;

        % Before-bump connection (or trace start)
        pre_ok = (bs <= 3);  % at trace edge = ok
        if ~pre_ok && bs > 1
            pre_col = trace_cols(bs - 1);
            pre_lo = max(1, baseline_y - connect_tol);
            pre_hi = min(nRows, baseline_y + connect_tol);
            if any(B_sensitive(pre_lo:pre_hi, pre_col))
                pre_ok = true;
            end
        end

        % After-bump connection (or trace end)
        post_ok = (be >= n_pts - 2);  % at trace edge = ok
        if ~post_ok && be < n_pts
            post_col = trace_cols(be + 1);
            % Use trace level after bump
            post_baseline = trace_rows(be);
            post_lo = max(1, post_baseline - connect_tol);
            post_hi = min(nRows, post_baseline + connect_tol);
            if any(B_sensitive(post_lo:post_hi, post_col))
                post_ok = true;
            end
        end

        if ~pre_ok || ~post_ok, continue; end

        % --- Apply: rewrite trace to follow B_sensitive peaks ---
        for ci = bs:be
            new_row = far_peak(ci);
            if isnan(new_row), continue; end
            % Hard floor
            if do_floor && trace_cols(ci) <= length(xaxis_y)
                ax_here = xaxis_y(trace_cols(ci));
                if ~isnan(ax_here)
                    new_row = max(new_row, round(ax_here));
                end
            end
            trace_rows(ci) = new_row;
        end
    end
end

% =========================================================================
%  POST-PROCESSING: SPARSE HORIZONTAL BRIDGE
% =========================================================================
% When a person draws perfectly horizontal on a grid line, the
% binaries pick up only sparse blobs. The tracer may coast through
% these regions, but the trace can have large jumps between blobs.
% This pass finds sections where the trace has large gaps or jumps
% between segments that are at similar y-levels, and bridges them
% with a horizontal line. Also extends the trace start if it begins
% late due to sparse evidence.

pp_hbridge = true;
if isfield(p, 'pp_hbridge'), pp_hbridge = p.pp_hbridge; end

if pp_hbridge && length(trace_cols) > 5
    hb_max_dy    = 15;   % max y-difference to consider "same level"
    hb_min_gap   = 10;   % min column gap to trigger bridge
    hb_max_gap   = 200;  % max column gap to bridge
    if isfield(p, 'pp_hb_max_dy'),  hb_max_dy  = p.pp_hb_max_dy;  end
    if isfield(p, 'pp_hb_min_gap'), hb_min_gap = p.pp_hb_min_gap; end
    if isfield(p, 'pp_hb_max_gap'), hb_max_gap = p.pp_hb_max_gap; end

    n_pts = length(trace_cols);

    % --- Check if trace starts late: extend backwards to y-axis ---
    % The true graph start is the y-axis (origin column), not where the
    % skeleton first appears. When people draw on the lowest grid
    % line, grid suppression erases the pencil and the skeleton starts
    % late. We detect this and extend horizontally back to the y-axis.
    yaxis_col = max(1, round(origo(1)));  % true graph start column
    min_late_cols = 20;  % trace must start at least this many cols late
    if isfield(p, 'pp_hb_min_late'), min_late_cols = p.pp_hb_min_late; end

    if trace_cols(1) > yaxis_col + min_late_cols
        start_y = trace_rows(1);

        % Check if the trace start is near the x-axis (low y-value).
        % This indicates the person was drawing near baseline /
        % on the grid line. We use a generous threshold since drawings
        % can be slightly above or below the axis.
        start_ax = xaxis_y(min(trace_cols(1), length(xaxis_y)));
        near_axis = ~isnan(start_ax) && abs(start_y - start_ax) < 50;

        % Also check: is start_y in the lower 25% of the graph?
        % (catches cases where axis detection is slightly off)
        graph_top = 1;
        graph_bot = round(mean(xaxis_y(~isnan(xaxis_y))));
        graph_height = graph_bot - graph_top;
        in_lower_quarter = (start_y > graph_bot - graph_height * 0.25);

        if near_axis || in_lower_quarter
            % Extend trace backwards to the y-axis at start_y.
            % No binary evidence required — we know the person
            % must have started at the y-axis. Grid suppression likely
            % erased the pencil marks in this region.
            ext_start = max(yaxis_col, 1);
            ext_cols = ext_start : trace_cols(1)-1;
            ext_cols = ext_cols(:)';  % ensure row vector like trace_cols
            ext_rows = repmat(start_y, 1, length(ext_cols));

            % Try to follow any surviving B_sensitive/B_trace evidence
            % backwards from the trace start to refine the y-level.
            % This handles slight slopes in the pencil line.
            tracked_y = start_y;
            for ei = length(ext_cols) : -1 : 1
                ec = ext_cols(ei);
                % Check B_sensitive first, then B_trace
                bs_lo = max(1, tracked_y - 10);
                bs_hi = min(nRows, tracked_y + 10);
                bs_px = find(B_sensitive(bs_lo:bs_hi, ec));
                if isempty(bs_px)
                    bs_px = find(B_trace(bs_lo:bs_hi, ec));
                end
                if ~isempty(bs_px)
                    bs_abs = bs_px + bs_lo - 1;
                    [~, best] = min(abs(bs_abs - tracked_y));
                    tracked_y = bs_abs(best);
                    ext_rows(ei) = tracked_y;
                else
                    ext_rows(ei) = tracked_y;  % hold last known level
                end
            end

            % Hard floor
            if do_floor
                for ei = 1:length(ext_cols)
                    if ext_cols(ei) <= length(xaxis_y)
                        ax_here = xaxis_y(ext_cols(ei));
                        if ~isnan(ax_here)
                            ext_rows(ei) = max(ext_rows(ei), round(ax_here));
                        end
                    end
                end
            end
            trace_cols = [ext_cols, trace_cols];
            trace_rows = [ext_rows, trace_rows];
            n_pts = length(trace_cols);
        end
    end

    % --- Bridge internal gaps where trace jumps between same-level segments ---
    % Find consecutive trace points with large column gaps but similar y-values.
    % Bridge decisions are made on the ORIGINAL trace geometry: col_gaps is
    % computed once and the loop runs BACKWARDS. Iterating high->low means an
    % insertion at gap gi only shifts indices AFTER gi (already decided) and
    % never disturbs the not-yet-processed lower-index gaps, so trace_cols(gi)/
    % trace_cols(gi+1) and col_gaps(gi) still refer to the original points.
    col_gaps = diff(trace_cols);
    for gi = length(col_gaps) : -1 : 1
        if col_gaps(gi) >= hb_min_gap && col_gaps(gi) <= hb_max_gap
            y_before = trace_rows(gi);
            y_after  = trace_rows(gi + 1);
            if abs(y_before - y_after) <= hb_max_dy
                % Same level — bridge with horizontal line at average y
                bridge_level = round(mean([y_before, y_after]));
                gap_cols = trace_cols(gi)+1 : trace_cols(gi+1)-1;
                gap_rows = repmat(bridge_level, 1, length(gap_cols));
                % Hard floor
                if do_floor
                    for ei = 1:length(gap_cols)
                        if gap_cols(ei) <= length(xaxis_y)
                            ax_here = xaxis_y(gap_cols(ei));
                            if ~isnan(ax_here)
                                gap_rows(ei) = max(gap_rows(ei), round(ax_here));
                            end
                        end
                    end
                end
                % Insert into trace arrays. Backward iteration keeps lower
                % indices valid, so col_gaps must NOT be recomputed here.
                trace_cols = [trace_cols(1:gi), gap_cols, trace_cols(gi+1:end)];
                trace_rows = [trace_rows(1:gi), gap_rows, trace_rows(gi+1:end)];
            end
        end
    end
    n_pts = length(trace_cols);
end

% =========================================================================
%  POST-PROCESSING: PEAK SHARPENING
% =========================================================================
% At spike tips, ascending and descending pencil lines converge. The tracer
% stops short because lookahead sees the line going back down. This pass
% finds local peaks in the trace and extends them to the true B_sensitive
% tip if the connected run goes further.

pp_peak_sharpen = true;
if isfield(p, 'pp_peak_sharpen'), pp_peak_sharpen = p.pp_peak_sharpen; end

if pp_peak_sharpen && length(trace_cols) > 10
    ps_win    = 8;
    ps_prom   = 6;
    ps_scols  = 5;
    ps_minext = 1;
    ps_walk_gap = 12;   % max gap (px) to jump during flood-fill walk
    if isfield(p, 'pp_ps_peak_window'),    ps_win      = p.pp_ps_peak_window;    end
    if isfield(p, 'pp_ps_min_prominence'), ps_prom     = p.pp_ps_min_prominence; end
    if isfield(p, 'pp_ps_search_cols'),    ps_scols    = p.pp_ps_search_cols;    end
    if isfield(p, 'pp_ps_min_extend'),     ps_minext   = p.pp_ps_min_extend;     end
    if isfield(p, 'pp_ps_walk_gap'),       ps_walk_gap = p.pp_ps_walk_gap;       end

    n_pts = length(trace_cols);

    % --- Build per-column B_sensitive extent lookup ---
    % For each column, precompute the sorted list of B_sensitive row indices.
    % This avoids repeated find() calls inside the loop.
    bs_col_cache = cell(1, nCols);
    for cc = 1:nCols
        bs_col_cache{cc} = find(B_sensitive(:, cc));
    end

    for ps_pass = 1:2
    for ti = (ps_win+1) : (n_pts - ps_win)
        tr = trace_rows(ti);
        tc = trace_cols(ti);

        % Get local neighborhood
        win_rows = trace_rows(ti-ps_win : ti+ps_win);

        % Detect if this is a local maximum or minimum
        is_max = (tr >= max(win_rows) - 1);
        is_min = (tr <= min(win_rows) + 1);
        if ~is_max && ~is_min, continue; end

        % Check prominence
        if is_max
            left_base  = min(trace_rows(ti-ps_win : ti-1));
            right_base = min(trace_rows(ti+1 : ti+ps_win));
            prominence = tr - max(left_base, right_base);
        else
            left_base  = max(trace_rows(ti-ps_win : ti-1));
            right_base = max(trace_rows(ti+1 : ti+ps_win));
            prominence = min(left_base, right_base) - tr;
        end
        if prominence < ps_prom, continue; end

        % --- Flood-fill walk through B_sensitive to find true tip ---
        % Instead of connected-run analysis, walk pixel by pixel from the
        % trace position in the peak direction. Jump gaps up to ps_walk_gap.
        % This handles fragmented B_sensitive at spike tips.
        best_tip = tr;

        for dc = -ps_scols : ps_scols
            cc = tc + dc;
            if cc < 1 || cc > nCols, continue; end

            bs_px = bs_col_cache{cc};
            if isempty(bs_px), continue; end

            if is_max
                % Walk UPWARD from trace position
                % Find B_sensitive pixels at or above (tr - 5) to start
                candidates = bs_px(bs_px >= tr - 5);
                if isempty(candidates), continue; end

                % Walk up: start from lowest candidate, jump gaps <= walk_gap
                candidates = sort(candidates, 'ascend');
                current = candidates(1);
                for pi = 2:length(candidates)
                    if candidates(pi) - current <= ps_walk_gap
                        current = candidates(pi);
                    else
                        break;  % gap too large — stop
                    end
                end
                if current > best_tip
                    best_tip = current;
                end
            else
                % Walk DOWNWARD from trace position
                candidates = bs_px(bs_px <= tr + 5);
                if isempty(candidates), continue; end

                candidates = sort(candidates, 'descend');
                current = candidates(1);
                for pi = 2:length(candidates)
                    if current - candidates(pi) <= ps_walk_gap
                        current = candidates(pi);
                    else
                        break;
                    end
                end
                if current < best_tip
                    best_tip = current;
                end
            end
        end

        % --- Multi-column confirmation ---
        % Require at least 2 of the searched columns to agree on extension
        % (have B_sensitive pixels within 10px of best_tip).
        % This prevents single-column noise from creating false tips.
        extension = abs(best_tip - tr);
        if extension >= ps_minext
            confirm_count = 0;
            for dc = -ps_scols : ps_scols
                cc = tc + dc;
                if cc < 1 || cc > nCols, continue; end
                bs_px = bs_col_cache{cc};
                if isempty(bs_px), continue; end
                if any(abs(bs_px - best_tip) <= 10)
                    confirm_count = confirm_count + 1;
                end
            end

            if confirm_count >= 2
                new_row = best_tip;
                if do_floor && tc <= length(xaxis_y)
                    ax_here = xaxis_y(tc);
                    if ~isnan(ax_here)
                        new_row = max(new_row, round(ax_here));
                    end
                end
                trace_rows(ti) = new_row;

                % --- PEAK HOLD ---
                % Walk forward and backward from the peak, holding at
                % peak level as long as B_sensitive confirms the peak
                % is still there. This handles backwards-drawn descents
                % where the pencil overlaps the peak for several columns.
                %
                % Only release when B_sensitive stops having pixels near
                % the peak row for several consecutive columns.
                hold_tol = 8;       % px: B_sensitive must be within this of peak
                hold_max_gap = 3;   % columns without confirmation before releasing
                hold_max_cols = 25; % max columns to hold (prevents runaway)

                for side = [1, -1]  % 1=forward (right), -1=backward (left)
                    consec_miss = 0;
                    for offset = 1:hold_max_cols
                        ni = ti + side * offset;
                        if ni < 1 || ni > n_pts, break; end

                        nc = trace_cols(ni);
                        if nc < 1 || nc > nCols, break; end

                        % Check B_sensitive at this column for peak-level pixels
                        bs_px = bs_col_cache{nc};
                        has_peak_evidence = false;
                        if ~isempty(bs_px)
                            if is_max
                                % Peak-level = pixels near or above new_row
                                has_peak_evidence = any(bs_px >= new_row - hold_tol);
                            else
                                has_peak_evidence = any(bs_px <= new_row + hold_tol);
                            end
                        end

                        if has_peak_evidence
                            consec_miss = 0;
                            % Hold trace at peak level (only move toward peak, never away)
                            if is_max && trace_rows(ni) < new_row
                                trace_rows(ni) = new_row;
                            elseif ~is_max && trace_rows(ni) > new_row
                                trace_rows(ni) = new_row;
                            end
                        else
                            consec_miss = consec_miss + 1;
                            if consec_miss >= hold_max_gap
                                break;  % B_sensitive no longer confirms peak — release
                            end
                        end
                    end
                end
            end
        end
    end
    end  % ps_pass
end

% =========================================================================
%  POST-PROCESSING: BOUNDARY CLAMPS (ceiling, left edge)
% =========================================================================
% 1. Y-axis ceiling: no trace point above the y-axis top (min row).
% 2. Left boundary: no trace point left of the y-axis (origin column).

% Ceiling clamp — trace_rows cannot exceed yaxis_top_row (top of graph
% = high row number in flipped image). min() keeps trace within bounds.
trace_rows = min(trace_rows, yaxis_top_row);

% Left boundary — remove any trace points left of the y-axis
valid_mask = trace_cols >= yaxis_col_origin;
trace_cols = trace_cols(valid_mask);
trace_rows = trace_rows(valid_mask);

% =========================================================================
%  POST-PROCESSING: GRID-AWARE SUPPORT AUDIT
% =========================================================================
% Uses known grid line positions to evaluate trace support. Evidence at
% grid lines is weighted lower (more likely debris) than evidence between
% grid lines (almost certainly pencil).

pp_support_audit = true;
if isfield(p, 'pp_support_audit'), pp_support_audit = p.pp_support_audit; end

if pp_support_audit && length(trace_cols) > 10

    % --- Parameters ---
    sa_num_grid    = 9;
    sa_grid_hw     = 8;
    sa_support_tol = 8;
    sa_grid_tol    = 4;
    sa_min_run     = 5;
    sa_ncols       = 3;
    sa_bump_radius = 60;
    if isfield(p, 'pp_sa_num_gridlines'),       sa_num_grid    = p.pp_sa_num_gridlines;       end
    if isfield(p, 'pp_sa_grid_halfwidth'),       sa_grid_hw     = p.pp_sa_grid_halfwidth;      end
    if isfield(p, 'pp_sa_support_tol'),          sa_support_tol = p.pp_sa_support_tol;         end
    if isfield(p, 'pp_sa_grid_support_tol'),     sa_grid_tol    = p.pp_sa_grid_support_tol;    end
    if isfield(p, 'pp_sa_min_run'),              sa_min_run     = p.pp_sa_min_run;             end
    if isfield(p, 'pp_sa_neighbor_cols'),        sa_ncols       = p.pp_sa_neighbor_cols;       end
    if isfield(p, 'pp_sa_bump_search_radius'),   sa_bump_radius = p.pp_sa_bump_search_radius;  end

    n_pts = length(trace_cols);

    % --- Compute grid line positions in pixel space ---
    % Origin (x-axis) is at xaxis_y row values; y-axis top is yaxis_top_row.
    % In flipped image: x-axis = low rows, y-axis top = high rows.
    % Grid lines at 10%, 20%, ..., 90% of the y-axis height.
    origin_row = round(mean(xaxis_y(~isnan(xaxis_y))));
    graph_height = yaxis_top_row - origin_row;  % positive (top > bottom in flipped)
    grid_rows = zeros(1, sa_num_grid);
    for gi = 1:sa_num_grid
        frac = gi / (sa_num_grid + 1);  % 1/10, 2/10, ..., 9/10
        grid_rows(gi) = round(origin_row + frac * graph_height);
    end

    % --- Phase 1: Mark support for each trace point ---
    is_supported = false(1, n_pts);
    on_grid      = false(1, n_pts);

    for ti = 1:n_pts
        tc = trace_cols(ti);
        tr = trace_rows(ti);

        % Check if this trace point is near a grid line
        at_grid = any(abs(tr - grid_rows) <= sa_grid_hw);
        on_grid(ti) = at_grid;

        % Choose tolerance based on grid proximity
        if at_grid
            tol = sa_grid_tol;   % stricter at grid lines
        else
            tol = sa_support_tol; % normal between grid lines
        end

        % Check B_sensitive support in this column and neighbors
        for dc = -sa_ncols : sa_ncols
            cc = tc + dc;
            if cc < 1 || cc > nCols, continue; end
            bs_lo = max(1, tr - tol);
            bs_hi = min(nRows, tr + tol);
            if any(B_sensitive(bs_lo:bs_hi, cc))
                is_supported(ti) = true;
                break;
            end
        end

        % B_trace is no longer used for support — only B_sensitive
        % is trusted to confirm trace positions.
    end

    % --- Phase 2: Find unsupported runs and handle them ---
    % Group consecutive unsupported points into runs
    unsup_runs = [];  % [start_idx, end_idx]
    in_run = false;
    rstart = 0;
    for ti = 1:n_pts
        if ~is_supported(ti) && ~in_run
            in_run = true;
            rstart = ti;
        elseif is_supported(ti) && in_run
            in_run = false;
            unsup_runs = [unsup_runs; rstart, ti-1]; %#ok<AGROW>
        end
    end
    if in_run
        unsup_runs = [unsup_runs; rstart, n_pts]; %#ok<AGROW>
    end

    for ri = 1:size(unsup_runs, 1)
        rs = unsup_runs(ri, 1);
        re = unsup_runs(ri, 2);
        run_len = re - rs + 1;
        if run_len < sa_min_run, continue; end

        % Get surrounding context
        pre_y  = trace_rows(max(1, rs-1));
        post_y = trace_rows(min(n_pts, re+1));
        run_y  = trace_rows(rs:re);
        mean_run_y = mean(run_y);

        % Is this run a JUMP (different level from surroundings)?
        surround_y = mean([pre_y, post_y]);
        is_jump = abs(mean_run_y - surround_y) > 15;

        % Is the run sitting on a grid line?
        run_on_grid = mean(on_grid(rs:re)) > 0.5;

        % Check if the run itself is a transition (large y-range within run).
        % If so, it's a real drop/rise, not a flat jump to a grid line.
        run_is_transition = range(run_y) > 30;

        if is_jump && run_on_grid && ~run_is_transition
            % --- Case A: False shoot-up/down to grid line ---
            % The trace jumped to a grid line without support.
            % Snap back to surrounding level.
            % Use linear interpolation from pre to post for smooth transition.
            for ci = rs:re
                frac = (ci - rs) / max(1, re - rs);
                new_row = round(pre_y + frac * (post_y - pre_y));
                % Hard floor
                if do_floor && trace_cols(ci) <= length(xaxis_y)
                    ax_here = xaxis_y(trace_cols(ci));
                    if ~isnan(ax_here)
                        new_row = max(new_row, round(ax_here));
                    end
                end
                trace_rows(ci) = new_row;
            end

        elseif ~is_jump
            % --- Case B: Flat unsupported run — possible missed bump ---
            % The trace is flat and unsupported. Search for B_sensitive
            % evidence far from the trace that indicates a missed bump.

            % Scan each column in the run for B_sensitive pixels far from trace
            bump_evidence = nan(1, run_len);  % row of best evidence
            for ci = 0:run_len-1
                idx = rs + ci;
                tc = trace_cols(idx);
                tr = trace_rows(idx);

                % Search above and below trace for B_sensitive
                search_lo = max(1, tr - sa_bump_radius);
                search_hi = min(nRows, tr + sa_bump_radius);
                bs_px = find(B_sensitive(search_lo:search_hi, tc));

                if ~isempty(bs_px)
                    bs_abs = bs_px + search_lo - 1;
                    % Filter out pixels AT grid lines (likely debris)
                    is_grid_px = false(size(bs_abs));
                    for ggi = 1:length(grid_rows)
                        is_grid_px = is_grid_px | (abs(bs_abs - grid_rows(ggi)) <= sa_grid_hw);
                    end
                    % Also filter out pixels near the trace (not a bump)
                    is_near_trace = abs(bs_abs - tr) <= sa_support_tol;
                    valid_px = bs_abs(~is_grid_px & ~is_near_trace);

                    if ~isempty(valid_px)
                        % Pick the one furthest from trace (bump peak)
                        [~, best] = max(abs(valid_px - tr));
                        bump_evidence(ci+1) = valid_px(best);
                    end
                end
            end

            % Need at least 3 columns with bump evidence to act
            has_evidence = ~isnan(bump_evidence);
            if sum(has_evidence) >= 3
                % Check that the evidence is roughly continuous
                % (not scattered debris)
                ev_rows = bump_evidence(has_evidence);
                if range(ev_rows) < sa_bump_radius  % not wildly scattered

                    % Rewrite: for columns with evidence, follow it.
                    % For columns without, interpolate.
                    % First, fill gaps in evidence by interpolation
                    ev_indices = find(has_evidence);
                    for ci = 0:run_len-1
                        idx = rs + ci;
                        if has_evidence(ci+1)
                            new_row = bump_evidence(ci+1);
                        else
                            % Find nearest evidence on each side
                            before = ev_indices(ev_indices <= ci+1);
                            after  = ev_indices(ev_indices >= ci+1);
                            if ~isempty(before) && ~isempty(after)
                                bi = before(end);
                                ai = after(1);
                                frac = (ci+1 - bi) / max(1, ai - bi);
                                new_row = round(bump_evidence(bi) + ...
                                    frac * (bump_evidence(ai) - bump_evidence(bi)));
                            elseif ~isempty(before)
                                new_row = bump_evidence(before(end));
                            elseif ~isempty(after)
                                new_row = bump_evidence(after(1));
                            else
                                continue;
                            end
                        end
                        % Hard floor
                        if do_floor && trace_cols(idx) <= length(xaxis_y)
                            ax_here = xaxis_y(trace_cols(idx));
                            if ~isnan(ax_here)
                                new_row = max(new_row, round(ax_here));
                            end
                        end
                        trace_rows(idx) = new_row;
                    end
                end
            end
        end
    end
end

% =========================================================================
%  POST-PROCESSING: END-OF-GRAPH DROP DETECTION
% =========================================================================
% The main tracer loop can't follow steep drops near the graph end because
% it searches near last_known_y and descends gradually. This dedicated pass
% scans the last portion of the trace for B_sensitive evidence significantly
% below the current trace level. If found consistently, it rewrites the
% trace to follow the drop.
%
% This is conservative: it only operates on the rightmost ~10% of columns
% and requires consistent evidence across multiple columns.

pp_end_drop = true;
if isfield(p, 'pp_end_drop'), pp_end_drop = p.pp_end_drop; end

if pp_end_drop && length(trace_cols) > 20
    ed_scan_frac   = 0.12;  % scan rightmost 12% of trace
    ed_min_drop    = 30;    % min pixels below trace to count as a drop
    ed_min_cols    = 3;     % need evidence in at least this many columns
    ed_connect_gap = 3;     % gap tolerance in B_sensitive connected runs
    ed_max_drop_frac = 0.4; % max drop as fraction of graph height

    n_pts = length(trace_cols);
    scan_start = round(n_pts * (1 - ed_scan_frac));
    scan_start = max(scan_start, 1);

    % Compute the stable trace level in the scan region (pre-drop)
    % Use the median of the first half of the scan window as baseline
    scan_mid = round((scan_start + n_pts) / 2);
    baseline_y = median(trace_rows(scan_start : min(scan_mid, n_pts)));

    % Compute x-axis exclusion zone and max drop limit
    origin_row_ed = round(mean(xaxis_y(~isnan(xaxis_y))));
    ed_axis_margin = 15;  % skip evidence within this many px of x-axis
    ed_graph_height = abs(yaxis_top_row - origin_row_ed);
    ed_max_drop = round(ed_max_drop_frac * ed_graph_height);

    % For each column in the scan region, look for B_sensitive evidence
    % below the baseline (indicating a drop the tracer missed)
    drop_evidence = nan(1, n_pts - scan_start + 1);  % target y per column
    for si = scan_start : n_pts
        tc = trace_cols(si);
        tr = trace_rows(si);

        % Search below the baseline for B_sensitive pixels
        % Exclude the x-axis zone to avoid picking up axis residuals
        search_lo = max(1, origin_row_ed + ed_axis_margin);
        search_hi = max(1, round(baseline_y) - ed_min_drop);
        % Also cap how far from baseline we search
        search_lo = max(search_lo, round(baseline_y) - ed_max_drop);

        if search_hi < search_lo, continue; end

        bs_px = find(B_sensitive(search_lo:search_hi, tc));
        if isempty(bs_px), continue; end

        bs_abs = bs_px + search_lo - 1;

        % Find the highest connected run that is still below baseline
        % (closest to the baseline = the drop target, not random debris)
        bs_abs = sort(bs_abs, 'descend');
        % Build gap-tolerant connected run from the top down
        current = bs_abs(1);
        for pi = 2:length(bs_abs)
            if current - bs_abs(pi) <= ed_connect_gap
                current = bs_abs(pi);
            else
                break;
            end
        end
        % The run spans from current (bottom) to bs_abs(1) (top)
        drop_target = bs_abs(1);  % highest pixel in the run (closest to baseline)

        drop_evidence(si - scan_start + 1) = drop_target;
    end

    % Check if we have consistent evidence
    has_ev = ~isnan(drop_evidence);
    n_ev = sum(has_ev);

    if n_ev >= ed_min_cols
        ev_rows = drop_evidence(has_ev);
        % Check that the evidence is reasonably continuous (not scattered)
        % and the drop isn't too large (> 40% of graph height = noise)
        mean_drop = abs(mean(ev_rows) - baseline_y);
        if range(ev_rows) < 80 && mean_drop <= ed_max_drop
            % Find the onset: first column with evidence
            ev_indices = find(has_ev);
            onset_local = ev_indices(1);
            onset_idx = scan_start + onset_local - 1;

            % Verify the trace before onset is at the baseline level
            % (i.e., the tracer didn't already catch the drop)
            pre_trace = trace_rows(max(1, onset_idx - 5) : onset_idx - 1);
            if ~isempty(pre_trace) && abs(mean(pre_trace) - baseline_y) < 20
                % Rewrite the trace from onset to end
                for ci = onset_idx : n_pts
                    local_idx = ci - scan_start + 1;
                    if local_idx >= 1 && local_idx <= length(drop_evidence) && has_ev(local_idx)
                        new_row = round(drop_evidence(local_idx));
                    else
                        % Interpolate: use nearest evidence
                        before = ev_indices(ev_indices <= local_idx);
                        after  = ev_indices(ev_indices >= local_idx);
                        if ~isempty(before) && ~isempty(after)
                            bi = before(end); ai = after(1);
                            frac = (local_idx - bi) / max(1, ai - bi);
                            new_row = round(drop_evidence(bi) + ...
                                frac * (drop_evidence(ai) - drop_evidence(bi)));
                        elseif ~isempty(before)
                            new_row = round(drop_evidence(before(end)));
                        elseif ~isempty(after)
                            new_row = round(drop_evidence(after(1)));
                        else
                            continue;
                        end
                    end
                    % Hard floor
                    if do_floor && trace_cols(ci) <= length(xaxis_y)
                        ax_here = xaxis_y(trace_cols(ci));
                        if ~isnan(ax_here)
                            new_row = max(new_row, round(ax_here));
                        end
                    end
                    trace_rows(ci) = new_row;
                end
            end
        end
    end
end

% =========================================================================
%  TAIL EXTENSION: extend trace horizontally to x-axis endpoint
% =========================================================================
% When the tracer runs out of evidence before the x-axis ends, extend the
% trace at the last known y-value. Placed after all post-processing so
% the flat tail is not modified by snap/audit/bump passes.
if ~isempty(trace_cols) && trace_cols(end) < xaxis_end_col
    ext_cols = (trace_cols(end)+1 : xaxis_end_col);
    ext_cols = ext_cols(:)';
    ext_rows = repmat(trace_rows(end), 1, length(ext_cols));
    trace_cols = [trace_cols, ext_cols];
    trace_rows = [trace_rows, ext_rows];
end

end
