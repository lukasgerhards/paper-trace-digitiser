function result = check_trace_support(imgPath, arr, x_range, axisInfo, tp, check_radius)
% CHECK_TRACE_SUPPORT  Check how much of a digitised trace is supported by ink.
%
%   result = check_trace_support(imgPath, arr, x_range, axisInfo, tp, check_radius)
%
%   Returns:
%     result.unsupported_fraction   : fraction of trace points without ink support
%     result.longest_unsupported_run : longest consecutive run of unsupported points

    I = flipud(imread(imgPath));
    I = imresize(I, tp.image_size);
    [Cut, ~] = imcrop(I, tp.cropRect);

    if size(Cut, 3) == 3
        gray = rgb2gray(Cut);
    else
        gray = Cut;
    end

    if isfield(tp, 'contrast_range') && isfield(tp, 'contrast_gamma')
        gray_adj = imadjust(gray, tp.contrast_range, [0 1], tp.contrast_gamma);
    else
        gray_adj = gray;
    end

    threshold = graythresh(gray_adj) * 255;
    ink_mask = gray_adj < threshold;
    [cut_h, cut_w] = size(ink_mask);

    ox = axisInfo.origin(1) - tp.cropRect(1);
    oy = axisInfo.origin(2) - tp.cropRect(2);
    x_end = axisInfo.x_end(1) - tp.cropRect(1);
    y_end = axisInfo.y_end(2) - tp.cropRect(2);

    graph_width_px  = x_end - ox;
    graph_height_px = y_end - oy;

    trace_x = ox + x_range * graph_width_px;
    trace_y = oy + arr * graph_height_px;
    n_points = length(trace_x);
    supported = false(1, n_points);

    for pt = 1:n_points
        tx = round(trace_x(pt));
        ty = round(trace_y(pt));
        if tx < 1 || tx > cut_w || ty < 1 || ty > cut_h
            continue;
        end
        y_lo = max(1, ty - check_radius);
        y_hi = min(cut_h, ty + check_radius);
        if any(ink_mask(y_lo:y_hi, tx))
            supported(pt) = true;
        end
    end

    result.unsupported_fraction = sum(~supported) / n_points;
    runs = diff([1, supported, 1]);
    run_starts = find(runs == -1);
    run_ends   = find(runs == 1);
    run_lengths = run_ends - run_starts;

    if ~isempty(run_lengths)
        result.longest_unsupported_run = max(run_lengths);
    else
        result.longest_unsupported_run = 0;
    end
end
