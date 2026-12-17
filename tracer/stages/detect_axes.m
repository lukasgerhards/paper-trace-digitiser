function [ax, pp] = detect_axes(pp, Cut, p)
% DETECT_AXES  Locate the graph axes, erase axis ink, build the tracer inputs.
%
%   Stage 2 of the digitiser. Finds the x- and y-axes with a Hough
%   transform, re-anchors them, and takes their intersection as the origin.
%
%   IMPORTANT: this stage both READS the preprocess binaries/grays and
%   WRITES axis-erased + graph-masked versions of them; the erased versions
%   are returned in pp. It also builds the axis-erased grayscales and the
%   graph-interior-filtered skeleton the tracer consumes.
%
%   INPUTS
%     pp    struct from preprocess_image (fields .B_trace, .B_nonsmooth,
%           .B_sensitive, .B_axes, .pad).
%     Cut   cropped source image (needed for full-image axis mapping and the
%           grayscale rebuild).
%     p     tracer parameter struct.
%
%   OUTPUTS
%     ax    axis geometry bundle:
%             .line1, .line2   (x-/y-axis line structs, re-anchored)
%             .origo           (axis intersection)
%             .vec2            (sign-corrected y-axis vector)
%             .xaxis_y         (1xnCols per-column x-axis row values)
%             .nRows, .nCols   (skeleton/image size)
%             .yaxis_top_row, .yaxis_col_origin  (ceiling/left clamps)
%             .image_size      (working image size)
%             .axisInfo        (origin/x_end/y_end/imgSize, in full-image px)
%     pp    updated bundle with axis-erased + graph-masked binaries and the
%           tracer grayscales/skeleton:
%             .B_trace, .B_nonsmooth, .B_sensitive (erased/masked)
%             .gray_raw, .gray_clean, .gray_norm
%             .filtered  (graph-interior skeleton)

% --- Unpack the preprocess bundle into the locals the stage body uses. ---
B_axes      = pp.B_axes;
B_trace     = pp.B_trace;
B_nonsmooth = pp.B_nonsmooth;
B_sensitive = pp.B_sensitive;
pad         = pp.pad;
image_size  = p.image_size;
cropRect    = p.cropRect;

% =========================================================================
%  FIND AXES
% =========================================================================

[line1, line2] = tracer_utils.find_axes(B_axes, p);

eq1 = tracer_utils.get_line_equation(line1);
eq2 = tracer_utils.get_line_equation(line2);
origo = tracer_utils.find_intersection(eq1, eq2);

% =========================================================================
%  X-AXIS LENGTH SAFETY NET
% =========================================================================
% The graph forms are standardised — the x-axis should always be the same
% length in the resized image. If Hough + extension stopped short,
% extend to the expected length along the detected direction.
%
% Set p.xaxis_expected_len from a correctly-detected graph.
% Use the diagnostic print below to calibrate.

xaxis_len = norm(line1.point2 - origo');
yaxis_len = norm(line2.point2 - origo');
fprintf('  [axis diag] x-axis length = %.1f px (endpoint col = %.0f)\n', ...
    xaxis_len, line1.point2(1));
fprintf('  [axis diag] y-axis length = %.1f px (endpoint row = %.0f)\n', ...
    yaxis_len, line2.point2(2));

if isfield(p, 'xaxis_expected_len') && p.xaxis_expected_len > 0
    expected_len = p.xaxis_expected_len;
    % Always extend to exactly the expected length if shorter.
    if xaxis_len < expected_len
        xdir = (line1.point2 - origo') / xaxis_len;
        line1.point2 = round(origo' + xdir * expected_len);
        % Clamp to image bounds
        line1.point2(1) = min(line1.point2(1), size(B_trace, 2));
        line1.point2(2) = max(1, min(line1.point2(2), size(B_trace, 1)));
        % Recompute equation
        eq1 = tracer_utils.get_line_equation(line1);
        origo = tracer_utils.find_intersection(eq1, eq2);
        fprintf('  [axis diag] x-axis EXTENDED to %.1f px (endpoint col = %.0f)\n', ...
            expected_len, line1.point2(1));
    end
end

if isfield(p, 'yaxis_expected_len') && p.yaxis_expected_len > 0
    expected_len_y = p.yaxis_expected_len;
    if yaxis_len < expected_len_y
        ydir = (line2.point2 - origo') / yaxis_len;
        line2.point2 = round(origo' + ydir * expected_len_y);
        % Clamp to image bounds
        line2.point2(1) = max(1, min(line2.point2(1), size(B_trace, 2)));
        line2.point2(2) = max(1, min(line2.point2(2), size(B_trace, 1)));
        % Recompute equation
        eq2 = tracer_utils.get_line_equation(line2);
        origo = tracer_utils.find_intersection(eq1, eq2);
        fprintf('  [axis diag] y-axis EXTENDED to %.1f px (endpoint row = %.0f)\n', ...
            expected_len_y, line2.point2(2));
    end
end

% =========================================================================
%  ERASE AXIS INK from trace binaries  (segment-based)
% =========================================================================

axis_erase_hw = 6;
if isfield(p, 'axis_erase_half_width')
    axis_erase_hw = p.axis_erase_half_width;
end

B_nonsmooth = tracer_utils.erase_axis_lines(B_nonsmooth, line1, line2, axis_erase_hw);
B_sensitive = tracer_utils.erase_axis_lines(B_sensitive, line1, line2, axis_erase_hw);

% B_trace uses a narrower erasure to preserve pencil drawn close to the axis
axis_erase_hw_trace = 3;
if isfield(p, 'axis_erase_half_width_trace')
    axis_erase_hw_trace = p.axis_erase_half_width_trace;
end
B_trace = tracer_utils.erase_axis_lines(B_trace, line1, line2, axis_erase_hw_trace);

% =========================================================================
%  MASK BINARIES TO GRAPH INTERIOR
% =========================================================================
% Zero out all pixels outside the graph area (bounded by x-axis below,
% y-axis left, and their projected top/right edges). This prevents the
% tracer from ever picking up debris outside the actual graph.

[mask_rows, mask_cols] = size(B_trace);
graph_mask = false(mask_rows, mask_cols);

% Build the graph boundary from detected axes:
%   - x-axis: line1 (origin → x-end)  = bottom edge
%   - y-axis: line2 (origin → y-end)  = left edge
%   - top edge: parallel to x-axis through y-axis top
%   - right edge: parallel to y-axis through x-axis end
mask_origo = origo';
mask_vec_x = line1.point2 - mask_origo;  % x-axis direction
mask_vec_y = line2.point2 - mask_origo;  % y-axis direction

% Vectorized: project all pixels onto axis directions at once
[mc_grid, mr_grid] = meshgrid(1:mask_cols, 1:mask_rows);
vx = mc_grid - mask_origo(1);
vy = mr_grid - mask_origo(2);

len_x_sq = dot(mask_vec_x, mask_vec_x);
len_y_sq = dot(mask_vec_y, mask_vec_y);

if len_x_sq > 0 && len_y_sq > 0
    t_x = (vx * mask_vec_x(1) + vy * mask_vec_x(2)) / len_x_sq;
    t_y = (vx * mask_vec_y(1) + vy * mask_vec_y(2)) / len_y_sq;
    % Right edge (t_x) uses generous margin (1.10) because x-axis
    % detection can stop short. Other boundaries are tight.
    graph_mask = (t_x >= -0.01) & (t_x <= 1.10) & ...
                 (t_y >= -0.01) & (t_y <= 1.02);
end

B_trace     = B_trace     & graph_mask;
B_nonsmooth = B_nonsmooth & graph_mask;
B_sensitive = B_sensitive & graph_mask;

% =========================================================================
%  MAP DETECTED AXES TO FULL-IMAGE COORDINATES
% =========================================================================

cut_h = size(Cut, 1);
cut_w = size(Cut, 2);
trimmed_h = cut_h - 2*pad + 1;
trimmed_w = cut_w - 2*pad + 1;

sx = trimmed_w / image_size(2);
sy = trimmed_h / image_size(1);

to_full = @(pt) [pt(1)*sx + (pad-1) + cropRect(1), ...
                 pt(2)*sy + (pad-1) + cropRect(2)];

% Ensure line2.point2 is the TOP of the y-axis (highest row in flipped image).
% Hough doesn't guarantee point ordering, so swap if needed.
line2.point1 = origo';
vec2 = tracer_utils.get_vector(line2);
% get_vector sign-corrects, so vec2 points toward the top.
% Reconstruct point2 from origin + vec2 to guarantee it's the top.
line2.point2 = origo' + vec2';

axisInfo.origin  = to_full(origo');
axisInfo.x_end   = to_full(line1.point2);
axisInfo.y_end   = to_full(line2.point2);
axisInfo.imgSize = image_size;

% =========================================================================
%  BOUNDING BOX FOR SKELETON FILTERING
% =========================================================================

point3 = [line1.point2(1) + vec2(1), line1.point2(2) + vec2(2)];

line3 = struct('point1', [line1.point2(1), line1.point2(2)], ...
               'point2', [point3(1), point3(2)]);
eq3 = tracer_utils.get_line_equation(line3);

line4 = struct('point1', [line2.point2(1), line2.point2(2)], ...
               'point2', [point3(1), point3(2)]);
eq4 = tracer_utils.get_line_equation(line4);

% =========================================================================
%  SKELETONISE and FILTER TO GRAPH INTERIOR
% =========================================================================

skel = bwmorph(B_nonsmooth, 'skel', inf);
[i, j] = find(skel > 0);

img_valid_points = false(size(B_trace));

for idx = 1:size(i, 1)
    coords = [j(idx), i(idx)];

    dist1 = tracer_utils.point_distance_from_line(coords, eq1);
    dist4 = tracer_utils.point_distance_from_line(coords, eq4);
    dist2 = tracer_utils.point_distance_from_line(coords, eq2);
    dist3 = tracer_utils.point_distance_from_line(coords, eq3);

    if abs(dist1) < p.axis_exclusion_margin || abs(dist2) < p.axis_exclusion_margin ...
            || abs(dist3) < p.axis_exclusion_margin || abs(dist4) < p.axis_exclusion_margin
        continue;
    end

    if dist1 > 0 || dist4 < 0
        continue;
    end

    if strcmp(eq2.type, 'y') && eq2.A < 0 && dist2 > 0
        continue;
    elseif (strcmp(eq2.type, 'x') || eq2.A >= 0) && dist2 < 0
        continue;
    end

    if strcmp(eq3.type, 'y') && eq3.A < 0 && dist3 < 0
        continue;
    elseif (strcmp(eq3.type, 'x') || eq3.A >= 0) && dist3 > 0
        continue;
    end

    img_valid_points(i(idx), j(idx)) = 1;
end

filtered = bwareafilt(img_valid_points, [p.skeleton_min_area, Inf]);

% =========================================================================
%  SEQUENTIAL LEFT-TO-RIGHT TRACE
% =========================================================================

[nRows, nCols] = size(filtered);

% --- Prepare grayscale images ---
% gray_raw: used by Priority 1 (ink validation) — kept unchanged because
%   Priority 1 only checks pixels that are already in the axis-erased
%   skeleton, so axis ink should rarely reach it.
% gray_clean: used by Priority 3 (darkness search) — axis ink inpainted
%   with paper brightness so the x-axis is never the "darkest pixel".
if size(Cut, 3) == 3
    gray_raw = rgb2gray(Cut);
else
    gray_raw = Cut;
end
pad_r = round(p.pad_fraction * min(size(gray_raw, 1), size(gray_raw, 2)));
gray_raw = gray_raw(pad_r:end-pad_r, pad_r:end-pad_r);
gray_raw = imresize(gray_raw, image_size);

gray_clean = tracer_utils.erase_axis_from_gray(gray_raw, line1, line2, axis_erase_hw);

% Normalized grayscale for vertical bridge search (Priority 3).
% Flat background ~1.0, pencil marks < 1.0.
gray_norm = tracer_utils.normalize_local_contrast(gray_clean, p.norm_sigma);

verbose = false;

% --- PRECOMPUTE X-AXIS Y-VALUES ---
% Used by: hard floor clamp, latch guard.
xaxis_y = nan(1, nCols);
x1 = line1.point1(1); y1 = line1.point1(2);
x2 = line1.point2(1); y2 = line1.point2(2);
dx_ax = x2 - x1;
if abs(dx_ax) > 1e-6
    xaxis_y = y1 + ((1:nCols) - x1) * (y2 - y1) / dx_ax;
else
    xaxis_y(:) = (y1 + y2) / 2;
end

% --- PRECOMPUTE Y-AXIS CEILING ---
% The y-axis top (line2.point2) is the maximum allowed y in pixel space.
% In the flipped image, "up" = lower row numbers, so this is the minimum
% allowed row value. No trace point should go above the y-axis top.
yaxis_top_row = round(line2.point2(2));  % row of y-axis top
yaxis_col_origin = round(origo(1));      % column of origin (y-axis)

% --- Pack outputs into the axis-geometry bundle. ---
ax = struct();
ax.line1            = line1;
ax.line2            = line2;
ax.origo            = origo;
ax.vec2             = vec2;
ax.xaxis_y          = xaxis_y;
ax.nRows            = nRows;
ax.nCols            = nCols;
ax.yaxis_top_row    = yaxis_top_row;
ax.yaxis_col_origin = yaxis_col_origin;
ax.image_size       = image_size;
ax.axisInfo         = axisInfo;

pp = struct();
pp.B_trace     = B_trace;
pp.B_nonsmooth = B_nonsmooth;
pp.B_sensitive = B_sensitive;
pp.gray_raw    = gray_raw;
pp.gray_clean  = gray_clean;
pp.gray_norm   = gray_norm;
pp.filtered    = filtered;
end
