function visualize_pipeline(image_path)
% VISUALIZE_PIPELINE  Show every stage of the preprocessing pipeline.
%
%   8-panel figure:
%     1. Original cropped image
%     2. Grayscale after red suppression (input to dot removal)
%     3. Dot mask overlay (what remove_grid_dots identifies as dots)
%     4. Cleaned grayscale (after dot removal — input to adaptive thresh)
%     5. B_axes   (strict Otsu, heavy blur)
%     6. B_trace  (adaptive Gaussian, light blur, grid suppressed)
%     7. Skeleton (from B_nonsmooth)
%     8. Hough axes on original

    if nargin < 1
        [file, path] = uigetfile({'*.jpeg;*.jpg', 'JPEG images'}, ...
            'Select a graph image to analyse');
        if isequal(file,0), return; end
        image_path = fullfile(path, file);
    end
    
    p = tracer_params();
    
    % --- Load and Crop ---
    I = flipud(imread(image_path));
    I = imresize(I, p.image_size);
    [Cut, ~] = imcrop(I, p.cropRect);
    
    % --- Manual preprocessing steps for visualisation ---
    
    % Step A: Red suppression
    if size(Cut, 3) == 3
        if isfield(p, 'red_suppress_enabled') && p.red_suppress_enabled
            Cut_clean = tracer_utils.suppress_red_grid(Cut, p);
            gray_trace_input = rgb2gray(Cut_clean);
        else
            gray_trace_input = rgb2gray(Cut);
        end
    else
        gray_trace_input = Cut;
    end
    
    % Step B: Pad + resize + auto-stretch (same as preprocess path B)
    pad = round(p.pad_fraction * min(size(gray_trace_input, 1), size(gray_trace_input, 2)));
    I_trace_raw = gray_trace_input(pad:end-pad, pad:end-pad);
    I_trace_raw = imresize(I_trace_raw, p.image_size);
    I_gentle = imadjust(I_trace_raw);
    
    % Step C: Dot removal — capture the mask for visualisation
    I_d = double(I_gentle);
    local_bg = medfilt2(I_d, [21, 21], 'symmetric');
    dark_diff = local_bg - I_d;
    dark_mask = dark_diff > p.dot_dark_threshold;
    
    CC = bwconncomp(dark_mask);
    stats = regionprops(CC, 'Area', 'MajorAxisLength', 'Eccentricity');
    dot_mask = false(size(I_gentle));
    pencil_mask = false(size(I_gentle));
    
    for k = 1:CC.NumObjects
        area = stats(k).Area;
        major = stats(k).MajorAxisLength;
        ecc  = stats(k).Eccentricity;
        
        is_small = area < p.dot_max_area;
        is_compact = ecc < p.dot_max_eccentricity;
        is_short = major < p.dot_max_axis;
        
        if is_small && (is_compact || is_short)
            dot_mask(CC.PixelIdxList{k}) = true;
        else
            pencil_mask(CC.PixelIdxList{k}) = true;
        end
    end
    
    if isfield(p, 'dot_inpaint_radius') && p.dot_inpaint_radius > 0
        dot_mask_dilated = imdilate(dot_mask, strel('disk', p.dot_inpaint_radius));
    else
        dot_mask_dilated = dot_mask;
    end
    
    I_cleaned = I_gentle;
    I_cleaned(dot_mask_dilated) = uint8(local_bg(dot_mask_dilated));

    % Step D2: Local contrast normalization (for display)
    I_norm = tracer_utils.normalize_local_contrast(I_cleaned, p.norm_sigma);

    % Step E: Full preprocess (to get final binaries)
    [B_trace, B_nonsmooth, ~, B_axes] = tracer_utils.preprocess(Cut, p.image_size, p);

    % Step F: Find axes and erase from trace binaries (as the digitiser does)
    axes_found = false;
    try
        [line1, line2] = tracer_utils.find_axes(B_axes, p);
        eq1 = tracer_utils.get_line_equation(line1);
        eq2 = tracer_utils.get_line_equation(line2);
        origo = tracer_utils.find_intersection(eq1, eq2);

        axis_erase_hw = 6;
        if isfield(p, 'axis_erase_half_width')
            axis_erase_hw = p.axis_erase_half_width;
        end

        B_nonsmooth = tracer_utils.erase_axis_lines(B_nonsmooth, line1, line2, axis_erase_hw);

        % B_trace uses narrower erasure
        axis_erase_hw_trace = 3;
        if isfield(p, 'axis_erase_half_width_trace')
            axis_erase_hw_trace = p.axis_erase_half_width_trace;
        end
        B_trace = tracer_utils.erase_axis_lines(B_trace, line1, line2, axis_erase_hw_trace);
        axes_found = true;
    catch ME
        fprintf('  Axis detection failed: %s\n', ME.message);
    end

    % Step F2: Skeleton (from axis-erased B_nonsmooth)
    skel = bwmorph(B_nonsmooth, 'skel', inf);

    % Step G: Run logged trace for priority visualisation
    trace_cols_vis = []; trace_rows_vis = []; priority_log_vis = [];
    if axes_found
        % Build B_sensitive (same as digitiser)
        if size(Cut, 3) == 3
            if isfield(p, 'red_suppress_enabled') && p.red_suppress_enabled
                Cut_s = tracer_utils.suppress_red_grid(Cut, p);
                gray_s = rgb2gray(Cut_s);
            else
                gray_s = rgb2gray(Cut);
            end
            gray_s = imadjust(gray_s, p.sensitive_contrast, [0 1]);
        else
            gray_s = imadjust(Cut, p.sensitive_contrast, [0 1]);
        end
        pad_s = round(p.pad_fraction * min(size(gray_s, 1), size(gray_s, 2)));
        I_sens = gray_s(pad_s:end-pad_s, pad_s:end-pad_s);
        I_sens = imresize(I_sens, p.image_size);
        I_sens = tracer_utils.remove_grid_dots(I_sens, p);
        T_sens = adaptthresh(I_sens, p.adapt_sensitivity, ...
            'ForegroundPolarity', 'dark', 'Statistic', 'gaussian', ...
            'NeighborhoodSize', p.adapt_neighborhood);
        B_sensitive = ~imbinarize(I_sens, T_sens);
        B_sensitive = bwareaopen(B_sensitive, p.sensitive_min_area);
        B_sensitive = tracer_utils.suppress_grid_lines(B_sensitive, p);
        B_sensitive = tracer_utils.erase_axis_lines(B_sensitive, line1, line2, axis_erase_hw);

        % Prepare grayscale
        if size(Cut, 3) == 3
            gray_raw = rgb2gray(Cut);
        else
            gray_raw = Cut;
        end
        pad_r = round(p.pad_fraction * min(size(gray_raw, 1), size(gray_raw, 2)));
        gray_raw = gray_raw(pad_r:end-pad_r, pad_r:end-pad_r);
        gray_raw = imresize(gray_raw, p.image_size);
        % Re-anchor the y-axis to the origin and sign-correct its vector
        % BEFORE building the grayscales, exactly as diagnose_image /
        % digitize_graph do (gray_clean/gray_norm are erased with this
        % corrected line2; line1 is unaffected).
        line2.point1 = origo';
        vec2 = tracer_utils.get_vector(line2);
        line2.point2 = origo' + vec2';

        gray_clean = tracer_utils.erase_axis_from_gray(gray_raw, line1, line2, axis_erase_hw);
        gray_norm  = tracer_utils.normalize_local_contrast(gray_clean, p.norm_sigma);

        % Filter the skeleton to the graph interior (the digitiser's
        % `filtered`) and precompute per-column x-axis y-values — the exact
        % inputs trace_line expects (mirrors diagnose_image STEP 7).
        point3 = [line1.point2(1) + vec2(1), line1.point2(2) + vec2(2)];
        line3 = struct('point1', [line1.point2(1), line1.point2(2)], ...
                       'point2', [point3(1), point3(2)]);
        line4 = struct('point1', [line2.point2(1), line2.point2(2)], ...
                       'point2', [point3(1), point3(2)]);
        eq3 = tracer_utils.get_line_equation(line3);
        eq4 = tracer_utils.get_line_equation(line4);

        [si, sj] = find(skel > 0);
        img_valid = false(size(skel));
        for idx = 1:numel(si)
            coords = [sj(idx), si(idx)];
            dist1 = tracer_utils.point_distance_from_line(coords, eq1);
            dist4 = tracer_utils.point_distance_from_line(coords, eq4);
            dist2 = tracer_utils.point_distance_from_line(coords, eq2);
            dist3 = tracer_utils.point_distance_from_line(coords, eq3);
            if abs(dist1) < p.axis_exclusion_margin || abs(dist2) < p.axis_exclusion_margin ...
                    || abs(dist3) < p.axis_exclusion_margin || abs(dist4) < p.axis_exclusion_margin
                continue;
            end
            if dist1 > 0 || dist4 < 0, continue; end
            if strcmp(eq2.type, 'y') && eq2.A < 0 && dist2 > 0, continue;
            elseif (strcmp(eq2.type, 'x') || eq2.A >= 0) && dist2 < 0, continue; end
            if strcmp(eq3.type, 'y') && eq3.A < 0 && dist3 < 0, continue;
            elseif (strcmp(eq3.type, 'x') || eq3.A >= 0) && dist3 > 0, continue; end
            img_valid(si(idx), sj(idx)) = 1;
        end
        filtered = bwareafilt(img_valid, [p.skeleton_min_area, Inf]);

        [~, nCols] = size(filtered);
        xaxis_y = nan(1, nCols);
        x1 = line1.point1(1); y1 = line1.point1(2);
        x2 = line1.point2(1); y2 = line1.point2(2);
        dx_ax = x2 - x1;
        if abs(dx_ax) > 1e-6
            xaxis_y = y1 + ((1:nCols) - x1) * (y2 - y1) / dx_ax;
        else
            xaxis_y(:) = (y1 + y2) / 2;
        end

        % Run the tracer (tracer/stages/trace_line.m) — the exact per-column
        % cascade the digitiser uses.
        bins   = struct('B_trace', B_trace, 'B_nonsmooth', B_nonsmooth, ...
                        'B_sensitive', B_sensitive);
        grayS  = struct('gray_raw', gray_raw, 'gray_clean', gray_clean, ...
                        'gray_norm', gray_norm);
        axinfo = struct('xaxis_y', xaxis_y, 'line1', line1, 'origo', origo);
        [trace_cols_vis, trace_rows_vis, plog_cols] = trace_line(bins, filtered, grayS, axinfo, p);

        % trace_line returns priority_log column-indexed; map to one priority
        % per recorded trace point so the panels stay aligned (as diagnose does).
        if ~isempty(trace_cols_vis)
            priority_log_vis = plog_cols(trace_cols_vis);
        else
            priority_log_vis = [];
        end
    end
    
    % --- Sigma values for display ---
    sigma_trace = p.gaussian_sigma;
    if isfield(p, 'trace_gaussian_sigma')
        sigma_trace = p.trace_gaussian_sigma;
    end
    
    % === PLOTTING ===
    [~, fname, ~] = fileparts(image_path);
    figure('Name', ['Pipeline: ' fname], ...
           'Position', [30, 50, 1900, 750]);
    
    % Panel 1: Original
    subplot(2,4,1);
    imshow(Cut);
    title('1. Original Cropped', 'FontSize', 10);
    
    % Panel 2: Grayscale (after red suppression, before dot removal)
    subplot(2,4,2);
    imshow(I_gentle);
    title('2. Grayscale (red suppressed)', 'FontSize', 10);
    
    % Panel 3: Dot mask overlay
    % Red = classified as dot (will be removed)
    % Green = classified as pencil/structure (survives)
    subplot(2,4,3);
    dot_overlay = repmat(I_gentle, [1, 1, 3]);
    % Red channel: boost where dots are
    r_ch = dot_overlay(:,:,1);
    r_ch(dot_mask_dilated) = 255;
    dot_overlay(:,:,1) = r_ch;
    % Green channel: boost where pencil fragments are
    g_ch = dot_overlay(:,:,2);
    g_ch(pencil_mask) = 255;
    dot_overlay(:,:,2) = g_ch;
    imshow(dot_overlay);
    title(sprintf('3. Dot detection (red=dot, green=kept)\n%d dots, %d kept', ...
        sum(dot_mask(:)>0), sum(pencil_mask(:)>0)), 'FontSize', 10);
    
    % Panel 4: Normalized image (background flattened)
    subplot(2,4,4);
    imshow(I_norm, [0.9 1.05]);
    title(sprintf('4. Normalized (\\sigma=%d, thresh=%.2f)', ...
        p.norm_sigma, p.norm_threshold), 'FontSize', 10);

    % Panel 5: B_axes
    subplot(2,4,5);
    imshow(B_axes);
    title(sprintf('5. B\\_axes (Otsu, \\sigma=%.1f)', p.gaussian_sigma), 'FontSize', 10);

    % Panel 6: B_trace (axis-erased)
    subplot(2,4,6);
    imshow(B_trace);
    title(sprintf('6. B\\_trace (norm<%.2f, axes erased)', ...
        p.norm_threshold), 'FontSize', 10);
    
    % Panel 7: Trace on original with priority colors
    subplot(2,4,7);
    imshow(Cut); hold on;
    if ~isempty(trace_cols_vis)
        pri_colors = {[0 0.5 1], [0 0.8 0], [1 0.5 0], [0.8 0 0.8], [0.6 0.6 0.6]};
        pri_names  = {'P1 skel', 'P2 sens', 'P3 trace', 'P4 vbridge', 'P5 coast'};
        for pri = 1:5
            mask = priority_log_vis == pri;
            if any(mask)
                plot(trace_cols_vis(mask), trace_rows_vis(mask), '.', ...
                    'Color', pri_colors{pri}, 'MarkerSize', 3);
            end
        end
        if axes_found
            plot([line1.point1(1) line1.point2(1)], [line1.point1(2) line1.point2(2)], 'g-', 'LineWidth', 1.5);
            plot([line2.point1(1) line2.point2(1)], [line2.point1(2) line2.point2(2)], 'g-', 'LineWidth', 1.5);
        end
    end
    hold off;
    title('7. Trace (b=P1 g=P2 o=P3 m=P4 gray=P5)', 'FontSize', 9);

    % Panel 8: Priority scatter (row vs col, colored by priority)
    subplot(2,4,8);
    if ~isempty(trace_cols_vis)
        scatter(trace_cols_vis, trace_rows_vis, 3, priority_log_vis, 'filled');
        colormap(gca, [0 0.5 1; 0 0.8 0; 1 0.5 0; 0.8 0 0.8; 0.6 0.6 0.6]);
        caxis([0.5 5.5]);
        cb = colorbar; cb.Ticks = 1:5; cb.TickLabels = {'P1','P2','P3','P4','P5'};
        set(gca, 'YDir', 'reverse');
        n_total = length(trace_cols_vis);
        n_counts = arrayfun(@(k) sum(priority_log_vis==k), 1:5);
        title(sprintf('8. Priority [P1=%d P2=%d P3=%d P4=%d P5=%d]', n_counts), 'FontSize', 9);
    else
        title('8. No trace data', 'FontSize', 10);
    end
    xlabel('Column'); ylabel('Row');

    sgtitle(strrep(fname, '_', '\_'), 'FontSize', 13, 'FontWeight', 'bold');
end
