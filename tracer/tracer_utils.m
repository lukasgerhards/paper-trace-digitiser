classdef tracer_utils
    % TRACER_UTILS Collection of helper functions for trace digitisation.
    
    methods(Static)
        
        % =================================================================
        %  COORDINATE TRANSFORMS
        % =================================================================
        
        function valid_points_transformed = transform_coordinates(j, i, ~, origo, ~, ~, vec_x, vec_y)
        % TRANSFORM_COORDINATES  Map pixel coords to normalised graph coords.
        %   Uses affine projection onto the detected axis vectors so that
        %   the coordinate system follows the actual (possibly tilted) axes.
        %   A point on the x-axis always gets y=0, a point on the y-axis
        %   always gets x=0, regardless of scan rotation.
        %
        %   vec_x: x-axis vector (origin → x-axis endpoint) in pixels
        %   vec_y: y-axis vector (origin → y-axis endpoint) in pixels
        %
        %   For each point P, solves: P - origin = t_x * vec_x + t_y * vec_y
        %   t_x ∈ [0,1] = normalised x, t_y ∈ [0,1] = normalised y.

            % Build 2x2 basis matrix: columns are the axis vectors
            A = [vec_x(1), vec_y(1); ...
                 vec_x(2), vec_y(2)];
            A_inv = inv(A);

            % Vectorised: subtract origin, then project
            dx = j(:)' - origo(1);  % 1 x N
            dy = i(:)' - origo(2);  % 1 x N

            valid_points_transformed = A_inv * [dx; dy];  % 2 x N: row1=t_x, row2=t_y
        end

        % =================================================================
        %  LINE GEOMETRY
        % =================================================================
        
        function dist = point_distance_from_line(point, eq)
            if strcmp(eq.type, 'x')
                dist = point(1) - eq.A;
            else
                dist = (eq.A * point(1) + -1 * point(2) + eq.B) / sqrt(eq.A^2 + 1);
            end
        end
        
        function coords = find_intersection(line1, line2)
            if strcmp(line1.type, 'x') && strcmp(line2.type, 'x')
                error('Lines are parallel (both vertical)');
            elseif strcmp(line1.type, 'y') && line1.A == 0 ...
                && strcmp(line2.type, 'y') && line2.A == 0
                error('Lines are parallel (both horizontal)');
            end
            if strcmp(line1.type, 'x')
                x = line1.A;
                y = line2.A * x + line2.B;
            elseif strcmp(line2.type, 'x')
                x = line2.A;
                y = line1.A * x + line1.B;
            else
                x = (line2.B - line1.B) / (line1.A - line2.A);
                y = line1.A * x + line1.B;
            end
            coords = [x; y];
        end
        
        function eq = get_line_equation(line)
            eq = struct();
            if line.point1(1) == line.point2(1)
                eq.type = 'x';
                eq.A = line.point1(1);
            else
                eq.type = 'y';
                eq.A = (line.point2(2) - line.point1(2)) / (line.point2(1) - line.point1(1));
                eq.B = -(line.point2(2) - line.point1(2)) * line.point1(1) / ...
                       (line.point2(1) - line.point1(1)) + line.point1(2);
            end
        end
        
        function vec = get_vector(line)
            vec = [line.point2(1) - line.point1(1); line.point2(2) - line.point1(2)];
            if sign(max(vec)) < 0
                vec = vec .* -1;
            end
        end
        
        % =================================================================
        %  LOCAL CONTRAST NORMALIZATION  (grayscale level)
        % =================================================================

        function I_norm = normalize_local_contrast(I_gray, sigma)
        % NORMALIZE_LOCAL_CONTRAST  Flatten background, expose pencil.
        %   Divides grayscale by a large-radius Gaussian-blurred version of
        %   itself.  Result: paper ~1.0, pencil < 1.0, bright spots > 1.0.
        %   A simple global threshold (e.g. < 0.97) then detects pencil
        %   uniformly, regardless of local illumination or nearby grid dots.
        %
        %   Uses imgaussfilt (separable) for speed.
            I_d = double(I_gray);
            local_mean = imgaussfilt(I_d, sigma, 'Padding', 'replicate');
            I_norm = I_d ./ max(local_mean, 1);
        end

        % =================================================================
        %  PRE-THRESHOLD GRID DOT REMOVAL  (grayscale level)
        % =================================================================

        function I_clean = remove_grid_dots(I_gray, p)
            if ~isfield(p, 'dot_removal_enabled') || ~p.dot_removal_enabled
                I_clean = I_gray;
                return;
            end
            
            I_d = double(I_gray);
            local_bg = medfilt2(I_d, [21, 21], 'symmetric');
            dark_diff = local_bg - I_d;
            dark_mask = dark_diff > p.dot_dark_threshold;
            
            CC = bwconncomp(dark_mask);
            stats = regionprops(CC, 'Area', 'MajorAxisLength', 'Eccentricity');
            
            dot_mask = false(size(I_gray));
            
            % Safety floor: components longer than this are pencil, never dots
            min_pencil_len = 40;
            if isfield(p, 'dot_min_pencil_length')
                min_pencil_len = p.dot_min_pencil_length;
            end

            for k = 1:CC.NumObjects
                area = stats(k).Area;
                major = stats(k).MajorAxisLength;
                ecc  = stats(k).Eccentricity;

                % Safety: long components are always pencil
                if major >= min_pencil_len
                    continue;
                end

                is_small = area < p.dot_max_area;
                is_compact = ecc < p.dot_max_eccentricity;
                is_short = major < p.dot_max_axis;

                if is_small && (is_compact || is_short)
                    dot_mask(CC.PixelIdxList{k}) = true;
                end
            end
            
            if isfield(p, 'dot_inpaint_radius') && p.dot_inpaint_radius > 0
                dot_mask = imdilate(dot_mask, strel('disk', p.dot_inpaint_radius));
            end
            
            I_clean = I_gray;
            I_clean(dot_mask) = uint8(local_bg(dot_mask));
        end
        
        % =================================================================
        %  PREPROCESSING  (dual-threshold)
        % =================================================================
        
        function [B_trace, B_nonsmooth, pad, B_axes] = preprocess(Cut, image_size, p)
            sigma_axes = p.gaussian_sigma;
            if isfield(p, 'trace_gaussian_sigma')
                sigma_trace = p.trace_gaussian_sigma;
            else
                sigma_trace = p.gaussian_sigma;
            end
            
            min_area_axes  = p.binarise_min_area_axes;
            min_area_trace = p.binarise_min_area_trace;
            
            if size(Cut, 3) == 3
                gray_raw = rgb2gray(Cut);
                if isfield(p, 'red_suppress_enabled') && p.red_suppress_enabled
                    Cut_clean = tracer_utils.suppress_red_grid(Cut, p);
                    gray_for_trace = rgb2gray(Cut_clean);
                else
                    gray_for_trace = gray_raw;
                end
            else
                gray_raw = Cut;
                gray_for_trace = Cut;
            end
            
            pad = round(p.pad_fraction * min(size(gray_raw, 1), size(gray_raw, 2)));
            
            I_raw = gray_raw(pad:end-pad, pad:end-pad);
            I_raw = imresize(I_raw, image_size);
            
            I_trace_raw = gray_for_trace(pad:end-pad, pad:end-pad);
            I_trace_raw = imresize(I_trace_raw, image_size);
            
            % PATH A: B_axes (strict Otsu, heavy blur)
            I_axes = imadjust(I_raw, p.gray_contrast, [0 1], p.gray_gamma);
            I_axes = imadjust(I_axes);
            I_axes_smooth = imgaussfilt(I_axes, sigma_axes);
            
            thresh_axes = graythresh(I_axes_smooth) * 255;
            B_axes = I_axes_smooth < thresh_axes;
            B_axes = bwareaopen(B_axes, min_area_axes);
            
            % Grid dot removal on trace grayscale
            I_gentle = imadjust(I_trace_raw);
            I_gentle = tracer_utils.remove_grid_dots(I_gentle, p);

            % Local contrast normalization: flattens background so pencil
            % becomes a uniform dip below 1.0 regardless of local
            % illumination or nearby grid darkness.
            I_norm = tracer_utils.normalize_local_contrast(I_gentle, p.norm_sigma);

            % PATH B: B_trace (light blur + global threshold on normalized)
            if sigma_trace > 0.1
                I_smooth_norm = imgaussfilt(I_norm, sigma_trace);
            else
                I_smooth_norm = I_norm;
            end

            % Use separate (more sensitive) threshold for B_trace if available
            if isfield(p, 'norm_threshold_trace')
                trace_thresh = p.norm_threshold_trace;
            else
                trace_thresh = p.norm_threshold;
            end
            B_trace = I_smooth_norm < trace_thresh;
            B_trace = bwareaopen(B_trace, min_area_trace);

            % PATH C: B_nonsmooth (no blur + global threshold on normalized)
            B_nonsmooth = I_norm < p.norm_threshold;
            B_nonsmooth = bwareaopen(B_nonsmooth, min_area_trace);
            
            % Grid suppression on trace binaries
            B_trace     = tracer_utils.suppress_grid_lines(B_trace, p);
            B_nonsmooth = tracer_utils.suppress_grid_lines(B_nonsmooth, p);
        end
        
        % =================================================================
        %  GRID LINE SUPPRESSION  (binary-level)
        % =================================================================
        
        function B_out = suppress_grid_lines(B_in, p)
            % Master toggle for morphological grid-LINE suppression.
            % Absent field => enabled (preserves current behaviour); a
            % present-and-false p.grid_suppress_enabled returns the binary
            % untouched (gridless-paper profile). Guards all call sites
            % (B_trace/B_nonsmooth in preprocess, B_sensitive in
            % preprocess_image), which all pass p.
            if isfield(p, 'grid_suppress_enabled') && ~p.grid_suppress_enabled
                B_out = B_in;
                return;
            end
            len = p.grid_suppress_length;
            bridge = 0;
            if isfield(p, 'grid_dot_bridge')
                bridge = p.grid_dot_bridge;
            end
            
            se_h = strel('line', len, 0);
            se_v = strel('line', len, 90);
            
            if bridge > 0
                se_bridge_h = strel('line', bridge, 0);
                se_bridge_v = strel('line', bridge, 90);
                
                B_closed_h = imclose(B_in, se_bridge_h);
                B_closed_v = imclose(B_in, se_bridge_v);
                
                grid_h = imopen(B_closed_h, se_h);
                grid_v = imopen(B_closed_v, se_v);
            else
                grid_h = imopen(B_in, se_h);
                grid_v = imopen(B_in, se_v);
            end
            
            grid_mask = grid_h | grid_v;
            grid_mask = imdilate(grid_mask, strel('disk', 1));
            
            B_out = B_in & ~grid_mask;
        end
        
        % =================================================================
        %  RED GRID LINE SUPPRESSION
        % =================================================================
        
        function Cut_clean = suppress_red_grid(Cut_rgb, p)
            hsv = rgb2hsv(Cut_rgb);
            H = hsv(:,:,1);
            S = hsv(:,:,2);
            
            red_mask = (H < p.red_hue_range(1) | H > p.red_hue_range(2)) ...
                       & S > p.red_sat_min;
            red_mask = imdilate(red_mask, strel('disk', 1));
            
            Cut_clean = Cut_rgb;
            for ch = 1:3
                channel = double(Cut_rgb(:,:,ch));
                local_bg = medfilt2(channel, [15 15], 'symmetric');
                channel(red_mask) = local_bg(red_mask);
                Cut_clean(:,:,ch) = uint8(channel);
            end
        end
        
        % =================================================================
        %  AXIS ERASURE FROM BINARY  (segment-based — the working version)
        % =================================================================
        
        function B_out = erase_axis_lines(B_in, line1, line2, half_width)
        % ERASE_AXIS_LINES  Remove detected axis ink from a binary.
        %   Uses the Hough segment endpoints (not equations) to draw a
        %   thick band along each axis and subtract it from the binary.
        
            [nRows, nCols] = size(B_in);
            axis_mask = false(nRows, nCols);
            axis_mask = draw_thick_line(axis_mask, line1, half_width, nRows, nCols);
            axis_mask = draw_thick_line(axis_mask, line2, half_width, nRows, nCols);
            B_out = B_in & ~axis_mask;
        end
        
        % =================================================================
        %  AXIS ERASURE FROM GRAYSCALE  (for Priority 3 fix)
        % =================================================================
        
        function I_out = erase_axis_from_gray(I_gray, line1, line2, half_width)
        % ERASE_AXIS_FROM_GRAY  Inpaint axis ink with local paper brightness.
        %   Only used for gray_clean which Priority 3 searches.
        %   Uses the same segment-based rasterization as binary erasure.
        
            [nRows, nCols] = size(I_gray);
            axis_mask = false(nRows, nCols);
            axis_mask = draw_thick_line(axis_mask, line1, half_width, nRows, nCols);
            axis_mask = draw_thick_line(axis_mask, line2, half_width, nRows, nCols);
            
            I_out = I_gray;
            local_bg = medfilt2(double(I_gray), [21 21], 'symmetric');
            I_out(axis_mask) = uint8(local_bg(axis_mask));
        end
        
        % =================================================================
        %  AXIS DETECTION
        % =================================================================

        function [pos_x, pos_y] = find_axes(B, p)
            % Try with default parameters first, then retry with relaxed
            % settings if y-axis is not found.
            retry_configs = {
                struct('num_peaks', p.hough_num_peaks, ...
                       'min_length', p.hough_min_length, ...
                       'peak_thresh', p.hough_peak_threshold);
                struct('num_peaks', 15, ...
                       'min_length', round(p.hough_min_length * 0.6), ...
                       'peak_thresh', p.hough_peak_threshold * 0.8);
                struct('num_peaks', 25, ...
                       'min_length', round(p.hough_min_length * 0.4), ...
                       'peak_thresh', p.hough_peak_threshold * 0.6);
            };

            [H, T, R] = hough(B);

            % Initialise axis-search state so that if EVERY retry returns zero
            % Hough lines (isempty(lines) -> continue before these are set),
            % the final `if ~x_axis_found` below still refers to a defined
            % variable and errors cleanly with find_axes:noXAxis instead of
            % "Undefined variable". Only matters for a totally blank/failed image.
            x_axis_found = false;
            pos_x = [];
            pos_y = [];

            for attempt = 1:length(retry_configs)
                cfg = retry_configs{attempt};
                P = houghpeaks(H, cfg.num_peaks, 'threshold', ...
                    ceil(cfg.peak_thresh * max(H(:))));
                lines = houghlines(B, T, R, P, 'FillGap', p.hough_fill_gap, ...
                    'MinLength', cfg.min_length);
                if isempty(lines), continue; end

                lengths = zeros(1, length(lines));
                masspoints = zeros(2, length(lines));
                for k = 1:length(lines)
                    lengths(k) = norm(lines(k).point1 - lines(k).point2);
                    masspoints(:, k) = mean([lines(k).point1; lines(k).point2])';
                end

                % Find x-axis: lowest line (highest y-pixel) with small angle
                x_axis_found = false;
                [~, sorted_idxs] = sort(masspoints(2,:));
                for idx = 1:numel(sorted_idxs)
                    pos_x = lines(sorted_idxs(idx));
                    vec = tracer_utils.get_vector(pos_x);
                    alpha = rad2deg(asin(vec(2) / vec(1)));
                    if abs(alpha) <= p.axis_max_angle
                        x_axis_found = true;
                        break;
                    end
                end
                if ~x_axis_found, continue; end

                % Extend x-axis endpoint
                pos_x = tracer_utils.extend_line_to_binary(pos_x, B);

                % Find y-axis: line orthogonal to x-axis
                vec1 = tracer_utils.get_vector(pos_x);
                y_axis_found = false;
                [~, sorted_idxs] = sort(masspoints(1,:));
                for idx = 1:numel(sorted_idxs)
                    pos_y = lines(sorted_idxs(idx));
                    vec2 = tracer_utils.get_vector(pos_y);
                    vec1n = vec1 ./ sqrt(sum(vec1.^2));
                    vec2n = vec2 ./ sqrt(sum(vec2.^2));
                    dot_prod = vec1n' * vec2n;
                    if dot_prod < p.axis_ortho_threshold
                        y_axis_found = true;
                        break;
                    end
                end
                if y_axis_found
                    pos_y = tracer_utils.extend_line_to_binary(pos_y, B);
                    return;
                end
            end

            % All attempts failed
            if ~x_axis_found
                error('find_axes:noXAxis', 'Could not find positive x-axis.');
            end
            error('find_axes:noYAxis', 'Could not find positive y-axis.');
        end

        function line_out = extend_line_to_binary(line_in, B)
        % EXTEND_LINE_TO_BINARY  Extend a Hough line segment to the full
        %   extent of foreground pixels in binary image B along its direction.
        %   Walks forward/backward from the segment endpoints checking a
        %   narrow perpendicular band. Stops after a short gap or max reach.

            [nRows, nCols] = size(B);
            hw = 3;        % half-width of perpendicular search band
            max_ext = 250; % max pixels to extend beyond Hough segment
            max_gap = 30;  % stop after this many consecutive empty steps
                           % (axes can have gaps near paper edges from scanning)

            p1 = line_in.point1;  % [x, y]
            p2 = line_in.point2;

            dx = p2(1) - p1(1);
            dy = p2(2) - p1(2);
            len = sqrt(dx^2 + dy^2);
            if len < 1
                line_out = line_in;
                return;
            end
            ux = dx / len;
            uy = dy / len;
            nx = -uy;
            ny = ux;

            % Walk forward from point2
            best_fwd = 0;
            consec_empty = 0;
            for step = 1:max_ext
                cx = round(p2(1) + step * ux);
                cy = round(p2(2) + step * uy);
                if cx < 1 || cx > nCols || cy < 1 || cy > nRows
                    break;
                end
                found = false;
                for w = -hw:hw
                    px = round(cx + w * nx);
                    py = round(cy + w * ny);
                    if px >= 1 && px <= nCols && py >= 1 && py <= nRows
                        if B(py, px)
                            found = true;
                            break;
                        end
                    end
                end
                if found
                    best_fwd = step;
                    consec_empty = 0;
                else
                    consec_empty = consec_empty + 1;
                    if consec_empty >= max_gap
                        break;
                    end
                end
            end

            % Walk backward from point1
            best_bwd = 0;
            consec_empty = 0;
            for step = 1:max_ext
                cx = round(p1(1) - step * ux);
                cy = round(p1(2) - step * uy);
                if cx < 1 || cx > nCols || cy < 1 || cy > nRows
                    break;
                end
                found = false;
                for w = -hw:hw
                    px = round(cx + w * nx);
                    py = round(cy + w * ny);
                    if px >= 1 && px <= nCols && py >= 1 && py <= nRows
                        if B(py, px)
                            found = true;
                            break;
                        end
                    end
                end
                if found
                    best_bwd = step;
                    consec_empty = 0;
                else
                    consec_empty = consec_empty + 1;
                    if consec_empty >= max_gap
                        break;
                    end
                end
            end

            % Extend endpoints
            line_out = line_in;
            if best_fwd > 0
                line_out.point2 = [round(p2(1) + best_fwd * ux), ...
                                   round(p2(2) + best_fwd * uy)];
            end
            if best_bwd > 0
                line_out.point1 = [round(p1(1) - best_bwd * ux), ...
                                   round(p1(2) - best_bwd * uy)];
            end
        end

    end
end

% =========================================================================
%  STANDALONE HELPER
% =========================================================================

function mask = draw_thick_line(mask, line_struct, half_w, nRows, nCols)
    p1 = line_struct.point1;
    p2 = line_struct.point2;
    
    dx = p2(1) - p1(1);
    dy = p2(2) - p1(2);
    len = sqrt(dx^2 + dy^2);
    
    if len < 1, return; end
    
    ux = dx / len;
    uy = dy / len;
    nx = -uy;
    ny =  ux;
    
    nSteps = ceil(len * 2);
    for s = 0:nSteps
        t = s / nSteps;
        cx = p1(1) + t * dx;
        cy = p1(2) + t * dy;
        
        for w = -half_w:half_w
            px = round(cx + w * nx);
            py = round(cy + w * ny);
            
            if px >= 1 && px <= nCols && py >= 1 && py <= nRows
                mask(py, px) = true;
            end
        end
    end
end