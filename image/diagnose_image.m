function diagnose_image(image_path, sessionType)
% DIAGNOSE_IMAGE  Step-by-step diagnostic of the full pipeline.
%
%   diagnose_image()                        — file picker
%   diagnose_image(PATH)                    — default x-axis layout
%   diagnose_image(PATH, 'default')         — specify session type
%
%   Produces two figures:
%
%   FIGURE 1 — BINARY IMAGE QUALITY (8 panels)
%     Shows every processing stage of the binary image creation.
%     This is where most problems originate.
%
%   FIGURE 2 — TRACER DECISIONS (3 panels)
%     Shows which priority fired at every column, where gaps occurred,
%     and the final trace overlaid on the original. The per-column cascade
%     is the tracer (tracer/stages/trace_line.m) — the exact function the
%     digitiser uses — so the priority colours reflect the ACTUAL tracer.
%     The digitiser's post-processing passes are NOT re-applied here, so
%     Figure 2 shows the raw per-column cascade decisions.
%
%   Use this to diagnose whether problems are in the BINARY stage
%   (fix thresholds, grid removal, etc.) or the TRACER stage
%   (fix search radius, gap width, etc.).

    if nargin < 1
        [file, path] = uigetfile({'*.jpeg;*.jpg'}, 'Select a graph image');
        if isequal(file,0), return; end
        image_path = fullfile(path, file);
    end
    if nargin < 2, sessionType = 'default'; end
    
    p = tracer_params();
    params = get_session_params(sessionType);
    
    [~, fname, ~] = fileparts(image_path);
    fprintf('\n====== DIAGNOSING: %s ======\n', fname);
    
    % =====================================================================
    %  STEP 1: Load and crop (same as digitiser)
    % =====================================================================
    
    I = flipud(imread(image_path));
    I = imresize(I, p.image_size);
    [Cut, ~] = imcrop(I, p.cropRect);
    fprintf('[1] Loaded and cropped. Size: %dx%d, Channels: %d\n', ...
        size(Cut,1), size(Cut,2), size(Cut,3));
    
    % =====================================================================
    %  STEP 2: Preprocess (dual-threshold)
    % =====================================================================
    
    [B_trace, B_nonsmooth, pad, B_axes] = tracer_utils.preprocess(Cut, p.image_size, p);
    fprintf('[2] Preprocessing done.\n');
    fprintf('    B_axes pixels:      %d\n', sum(B_axes(:)));
    fprintf('    B_trace pixels:     %d\n', sum(B_trace(:)));
    fprintf('    B_nonsmooth pixels: %d\n', sum(B_nonsmooth(:)));
    
    % =====================================================================
    %  STEP 3: Find axes
    % =====================================================================
    
    try
        [line1, line2] = tracer_utils.find_axes(B_axes, p);
        eq1 = tracer_utils.get_line_equation(line1);
        eq2 = tracer_utils.get_line_equation(line2);
        origo = tracer_utils.find_intersection(eq1, eq2);
        fprintf('[3] Axes found. Origin: (%.0f, %.0f)\n', origo(1), origo(2));
        fprintf('    X-axis: (%.0f,%.0f)-(%.0f,%.0f)\n', ...
            line1.point1(1), line1.point1(2), line1.point2(1), line1.point2(2));
        fprintf('    Y-axis: (%.0f,%.0f)-(%.0f,%.0f)\n', ...
            line2.point1(1), line2.point1(2), line2.point2(1), line2.point2(2));
    catch ME
        fprintf('[3] AXIS DETECTION FAILED: %s\n', ME.message);
        return;
    end
    
    % =====================================================================
    %  STEP 4: Axis erasure from binaries
    % =====================================================================
    
    axis_erase_hw = 6;
    if isfield(p, 'axis_erase_half_width')
        axis_erase_hw = p.axis_erase_half_width;
    end
    
    B_nonsmooth_pre = B_nonsmooth;  % save for comparison
    B_nonsmooth = tracer_utils.erase_axis_lines(B_nonsmooth, line1, line2, axis_erase_hw);

    B_sensitive_for_diag = build_B_sensitive(Cut, p);
    B_sensitive_pre = B_sensitive_for_diag;
    B_sensitive_for_diag = tracer_utils.erase_axis_lines(B_sensitive_for_diag, line1, line2, axis_erase_hw);

    % B_trace uses narrower erasure to preserve pencil near the axis
    axis_erase_hw_trace = 3;
    if isfield(p, 'axis_erase_half_width_trace')
        axis_erase_hw_trace = p.axis_erase_half_width_trace;
    end
    B_trace = tracer_utils.erase_axis_lines(B_trace, line1, line2, axis_erase_hw_trace);

    erased_pixels = sum(B_nonsmooth_pre(:)) - sum(B_nonsmooth(:));
    fprintf('[4] Axis erasure: B_nonsmooth hw=%d (%d px removed), B_trace hw=%d\n', ...
        axis_erase_hw, erased_pixels, axis_erase_hw_trace);
    
    % =====================================================================
    %  STEP 5: Skeleton
    % =====================================================================
    
    skel = bwmorph(B_nonsmooth, 'skel', inf);
    fprintf('[5] Skeleton: %d pixels\n', sum(skel(:)));
    
    % =====================================================================
    %  STEP 6: Prepare grayscale images
    % =====================================================================
    
    if size(Cut, 3) == 3
        gray_raw = rgb2gray(Cut);
    else
        gray_raw = Cut;
    end
    pad_r = round(p.pad_fraction * min(size(gray_raw, 1), size(gray_raw, 2)));
    gray_raw = gray_raw(pad_r:end-pad_r, pad_r:end-pad_r);
    gray_raw = imresize(gray_raw, p.image_size);
    
    % Re-anchor the y-axis to the origin and sign-correct its vector BEFORE
    % building the grayscales — the digitiser (digitize_graph)
    % erases the axis from gray using this corrected line2, and trace_line
    % reads gray_clean (P2 ink-bypass) and gray_norm (P4c darkness fallback).
    % Depends only on origo and the raw line2 from find_axes. The STEP 4
    % binary axis-erasure intentionally used the pre-anchored line2, exactly
    % as the digitiser does. line1 (x-axis) is unaffected.
    line2.point1 = origo';
    vec2 = tracer_utils.get_vector(line2);
    line2.point2 = origo' + vec2';

    gray_clean = tracer_utils.erase_axis_from_gray(gray_raw, line1, line2, axis_erase_hw);
    
    % gray_norm: background-flattened grayscale used by trace_line's P4
    % vertical-bridge darkness fallback. Built exactly as the digitiser does
    % (no grid suppression here — matches digitize_graph).
    gray_norm = tracer_utils.normalize_local_contrast(gray_clean, p.norm_sigma);

    fprintf('[6] Grayscale prepared. gray_raw, gray_clean, gray_norm ready.\n');
    
    % =====================================================================
    %  STEP 7: Bounding box, skeleton interior filter, x-axis y-values
    %          Mirrors digitize_graph so trace_line receives
    %          exactly the inputs the real digitiser feeds it (the filtered
    %          skeleton = the digitiser's `filtered`). line2 was already
    %          re-anchored to the origin in STEP 6 (before the grayscales),
    %          matching the digitiser's ordering; vec2 is reused here.
    % =====================================================================

    % Bounding-box lines 3 & 4 (top and right edges of the graph interior).
    point3 = [line1.point2(1) + vec2(1), line1.point2(2) + vec2(2)];
    line3 = struct('point1', [line1.point2(1), line1.point2(2)], ...
                   'point2', [point3(1), point3(2)]);
    line4 = struct('point1', [line2.point2(1), line2.point2(2)], ...
                   'point2', [point3(1), point3(2)]);
    eq3 = tracer_utils.get_line_equation(line3);
    eq4 = tracer_utils.get_line_equation(line4);

    % Keep only skeleton pixels strictly inside the four axis-bounded edges.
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
    fprintf('[7] Skeleton filtered to graph interior: %d pixels\n', sum(filtered(:)));

    % Per-column x-axis y-values (hard-floor / latch reference in trace_line).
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

    % =====================================================================
    %  STEP 8: Run the tracer
    % =====================================================================

    fprintf('[8] Running trace...\n');
    bins   = struct('B_trace', B_trace, 'B_nonsmooth', B_nonsmooth, ...
                    'B_sensitive', B_sensitive_for_diag);
    grayS  = struct('gray_raw', gray_raw, 'gray_clean', gray_clean, ...
                    'gray_norm', gray_norm);
    axinfo = struct('xaxis_y', xaxis_y, 'line1', line1, 'origo', origo);
    [trace_cols, trace_rows, priority_log] = trace_line(bins, filtered, grayS, axinfo, p);

    % trace_line returns priority_log column-indexed (1 x nCols). Map it to
    % one priority per recorded trace point so the figures stay aligned with
    % trace_cols / trace_rows.
    if ~isempty(trace_cols)
        pri_per_point = priority_log(trace_cols);
    else
        pri_per_point = [];
    end

    n_total = length(trace_cols);
    n_p1 = sum(pri_per_point == 1);
    n_p2 = sum(pri_per_point == 2);
    n_p3 = sum(pri_per_point == 3);
    n_p4 = sum(pri_per_point == 4);
    n_p5 = sum(pri_per_point == 5);
    fprintf('    Trace points: %d\n', n_total);
    fprintf('    Priority 1 (skeleton):  %d (%.0f%%)\n', n_p1, 100*n_p1/max(n_total,1));
    fprintf('    Priority 2 (sensitive): %d (%.0f%%)\n', n_p2, 100*n_p2/max(n_total,1));
    fprintf('    Priority 3 (B_trace):   %d (%.0f%%)\n', n_p3, 100*n_p3/max(n_total,1));
    fprintf('    Priority 4 (v-bridge):  %d (%.0f%%)\n', n_p4, 100*n_p4/max(n_total,1));
    fprintf('    Priority 5 (coast):     %d (%.0f%%)\n', n_p5, 100*n_p5/max(n_total,1));
    
    % =====================================================================
    %  FIGURE 1: BINARY IMAGE QUALITY
    % =====================================================================
    
    fig1 = figure('Name', ['Binary Quality: ' fname], ...
                  'Position', [30, 400, 1900, 700]);
    
    subplot(2,4,1); imshow(Cut);
    title('1. Original', 'FontSize', 10);
    
    subplot(2,4,2); imshow(B_axes);
    title('2. B\_axes (Otsu)', 'FontSize', 10);
    
    subplot(2,4,3); imshow(B_trace);
    title(sprintf('3. B\\_trace (axis erase hw=%d)', axis_erase_hw_trace), 'FontSize', 10);
    
    subplot(2,4,4); imshow(B_nonsmooth_pre);
    title('4. B\_nonsmooth BEFORE axis erase', 'FontSize', 10);
    
    subplot(2,4,5); imshow(B_nonsmooth);
    title(sprintf('5. B\\_nonsmooth AFTER erase (hw=%d)', axis_erase_hw), 'FontSize', 10);
    
    subplot(2,4,6); imshow(skel);
    title('6. Skeleton', 'FontSize', 10);
    
    subplot(2,4,7); imshow(B_sensitive_for_diag);
    title('7. B\_sensitive (axis erased)', 'FontSize', 10);
    
    % Panel 8: gray_raw vs gray_clean difference
    subplot(2,4,8);
    diff_img = abs(double(gray_raw) - double(gray_clean));
    imshow(diff_img, [0 50]);
    title('8. Axis erasure in grayscale', 'FontSize', 10);
    colorbar;
    
    sgtitle(sprintf('BINARY QUALITY: %s', strrep(fname, '_', '\_')), ...
        'FontSize', 13, 'FontWeight', 'bold');
    
    % =====================================================================
    %  FIGURE 2: TRACER DECISIONS
    % =====================================================================
    
    fig2 = figure('Name', ['Tracer: ' fname], ...
                  'Position', [30, 50, 1900, 350]);
    
    % Panel 1: Priority map
    subplot(1,3,1);
    if ~isempty(trace_cols)
        scatter(trace_cols, trace_rows, 3, pri_per_point, 'filled');
        colormap(gca, [0 0.5 1; 0 0.8 0; 1 0.5 0; 0.8 0 0.8; 0.6 0.6 0.6]);  % P1=blue, P2=green, P3=orange, P4=purple, P5=gray
        caxis([0.5 5.5]);
        cb = colorbar; cb.Ticks = [1 2 3 4 5]; cb.TickLabels = {'P1 skel', 'P2 sens', 'P3 trace', 'P4 vbridge', 'P5 coast'};
        set(gca, 'YDir', 'reverse');
    end
    title('Priority decisions per column', 'FontSize', 10);
    xlabel('Column'); ylabel('Row');

    % Panel 2: Priority timeline
    subplot(1,3,2);
    if ~isempty(trace_cols)
        plot(trace_cols(pri_per_point==1), ones(sum(pri_per_point==1),1)*1, 'b.', 'MarkerSize', 2); hold on;
        plot(trace_cols(pri_per_point==2), ones(sum(pri_per_point==2),1)*2, 'g.', 'MarkerSize', 2);
        plot(trace_cols(pri_per_point==3), ones(sum(pri_per_point==3),1)*3, '.', 'Color', [1 0.5 0], 'MarkerSize', 2);
        plot(trace_cols(pri_per_point==4), ones(sum(pri_per_point==4),1)*4, 'm.', 'MarkerSize', 2);
        plot(trace_cols(pri_per_point==5), ones(sum(pri_per_point==5),1)*5, '.', 'Color', [0.6 0.6 0.6], 'MarkerSize', 2);
        hold off;
        ylim([0.5 5.5]); yticks([1 2 3 4 5]); yticklabels({'P1 skel', 'P2 sens', 'P3 trace', 'P4 vbridge', 'P5 coast'});
    end
    title('Which priority fired where', 'FontSize', 10);
    xlabel('Column (left to right)');
    
    % Panel 3: Trace on original
    subplot(1,3,3);
    imshow(Cut); hold on;
    if ~isempty(trace_cols)
        % Color by priority
        pri_colors = {'b', 'g', [1 0.5 0], 'm', [0.6 0.6 0.6]};
        for pri = [1 2 3 4 5]
            mask = pri_per_point == pri;
            if any(mask)
                c = pri_colors{pri};
                if ischar(c)
                    plot(trace_cols(mask), trace_rows(mask), [c '.'], 'MarkerSize', 2);
                else
                    plot(trace_cols(mask), trace_rows(mask), '.', 'Color', c, 'MarkerSize', 2);
                end
            end
        end
    end
    % Draw detected axes
    plot([line1.point1(1) line1.point2(1)], [line1.point1(2) line1.point2(2)], 'g-', 'LineWidth', 1.5);
    plot([line2.point1(1) line2.point2(1)], [line2.point1(2) line2.point2(2)], 'g-', 'LineWidth', 1.5);
    hold off;
    title('Trace (b=P1, g=P2, o=P3, m=P4, gray=P5)', 'FontSize', 10);

    sgtitle(sprintf('TRACER: %s  [P1=%d P2=%d P3=%d P4=%d P5=%d]', ...
        strrep(fname, '_', '\_'), n_p1, n_p2, n_p3, n_p4, n_p5), ...
        'FontSize', 13, 'FontWeight', 'bold');
    
    fprintf('\n====== DONE ======\n');
end


%% ========================================================================
%  BUILD B_SENSITIVE  (same logic as in digitize)
%  ========================================================================
function B_sensitive = build_B_sensitive(Cut, p)
    if size(Cut, 3) == 3
        if isfield(p, 'red_suppress_enabled') && p.red_suppress_enabled
            Cut_clean = tracer_utils.suppress_red_grid(Cut, p);
            gray_sensitive = rgb2gray(Cut_clean);
        else
            gray_sensitive = rgb2gray(Cut);
        end
        gray_sensitive = imadjust(gray_sensitive, p.sensitive_contrast, [0 1]);
    else
        gray_sensitive = imadjust(Cut, p.sensitive_contrast, [0 1]);
    end
    pad_s = round(p.pad_fraction * min(size(gray_sensitive, 1), size(gray_sensitive, 2)));
    I_sens = gray_sensitive(pad_s:end-pad_s, pad_s:end-pad_s);
    I_sens = imresize(I_sens, p.image_size);
    I_sens = tracer_utils.remove_grid_dots(I_sens, p);

    T_sens = adaptthresh(I_sens, p.adapt_sensitivity, ...
        'ForegroundPolarity', 'dark', ...
        'Statistic', 'gaussian', ...
        'NeighborhoodSize', p.adapt_neighborhood);
    B_sensitive = ~imbinarize(I_sens, T_sens);
    B_sensitive = bwareaopen(B_sensitive, p.sensitive_min_area);
    B_sensitive = tracer_utils.suppress_grid_lines(B_sensitive, p);
end
