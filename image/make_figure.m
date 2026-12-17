function fig = make_figure(x_range, arr, params, fileName, imgPath, axisInfo)
% MAKE_FIGURE  Overlay digitised trace on original graph scan.
%
%   Uses the detected axis positions (from the Hough transform) to place
%   the trace exactly on top of the original graph.
    % Load image same way the digitiser does
    image_size = axisInfo.imgSize;
    origImg = flipud(imread(imgPath));
    origImg = imresize(origImg, image_size);
    [imgH, imgW, ~] = size(origImg);
    % Extract axis geometry in pixel coords
    ox = axisInfo.origin(1);    % origin x
    oy = axisInfo.origin(2);    % origin y
    xx = axisInfo.x_end(1);     % x-axis right end
    xy = axisInfo.x_end(2);     % x-axis right end y
    yx = axisInfo.y_end(1);     % y-axis top end x
    yy = axisInfo.y_end(2);     % y-axis top end y
    % Axis vectors (origin → endpoint), same as the affine transform uses
    vec_x = [xx - ox; xy - oy];  % x-axis direction (full length)
    vec_y = [yx - ox; yy - oy];  % y-axis direction (full length)
    % Force both to row vectors so MATLAB doesn't broadcast into a matrix
    x_range = x_range(:)';
    arr     = arr(:)';
    % Map trace from [0,1] back to pixel positions using affine inverse:
    %   pixel = origin + t_x * vec_x + t_y * vec_y
    % This follows the actual (possibly tilted) axes, so the overlay
    % sits exactly on the pencil line.
    trace_x = ox + x_range * vec_x(1) + arr * vec_y(1);
    trace_y = oy + x_range * vec_x(2) + arr * vec_y(2);
    % Create figure
    fig = figure('Visible', 'off');
    % Show original scan
    image('CData', origImg, ...
          'XData', [0 imgW], ...
          'YData', [0 imgH]);
    set(gca, 'YDir', 'normal');
    hold on;
    % Digitised trace (blue solid)
    plot(trace_x, trace_y, 'b-', 'LineWidth', 2);
    % Draw detected axes (green) for visualisation
    plot([ox xx], [oy xy], 'g-', 'LineWidth', 1.5);
    plot([ox yx], [oy yy], 'g-', 'LineWidth', 1.5);
    % Formatting
    xlim([0 imgW]);
    ylim([0 imgH]);
    set(gca, 'XTick', [], 'YTick', []);
    box off;
    title(strrep(fileName, '_', ' '), 'FontSize', 10);
    hold off;
end