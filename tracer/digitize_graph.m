function [y_points, axisInfo] = digitize_graph(path_to_image, x_points, p_override)
% DIGITIZE_GRAPH  Digitise a hand-drawn trace.
%
%   Thin orchestrator over the stage modules in tracer/stages/:
%     load -> preprocess_image -> detect_axes -> trace_line
%          -> postprocess_trace -> fit_output
%
%   Signature:
%     [y_points, axisInfo] = digitize_graph(path_to_image, x_points, p_override)
%
%   Loads and crops the scan, then runs the five stage modules in order and
%   returns the 1000 evenly-spaced y-values.

% =========================================================================
%  LOAD PARAMETERS
% =========================================================================

% The 3rd arg p_override may be:
%   - absent / empty  -> tracer_params() defaults (unchanged).
%   - a struct        -> MERGE onto defaults via apply_overrides, so a
%                        PARTIAL override keeps every default field (the
%                        stages read fields the caller may not have set).
%                        A FULL struct overwrites
%                        every field, reproducing the old replace exactly.
%   - a char/string   -> a named profile: get_profile(name).
if nargin < 3 || isempty(p_override)
    p = tracer_params();
elseif isstruct(p_override)
    p = apply_overrides(tracer_params(), p_override);
elseif ischar(p_override) || isstring(p_override)
    p = get_profile(p_override);
else
    error('digitize_graph:badOverride', ...
          'p_override must be a struct or a profile name (char/string); got %s.', ...
          class(p_override));
end

image_size   = p.image_size;
cropRect     = p.cropRect;
search_radius    = p.search_radius;
max_gap_width    = p.max_gap_width;
darkness_threshold = p.darkness_threshold;

% =========================================================================
%  LOAD and CROP
% =========================================================================

I = flipud(imread(path_to_image));
I = imresize(I, image_size);
[Cut, ~] = imcrop(I, cropRect);

% =========================================================================
%  PREPROCESS to BINARY   (tracer/stages/preprocess_image.m)
% =========================================================================

pp = preprocess_image(Cut, p);

% =========================================================================
%  FIND AXES + ERASE + BUILD TRACER INPUTS   (tracer/stages/detect_axes.m)
% =========================================================================

[ax, pp] = detect_axes(pp, Cut, p);

% =========================================================================
%  SEQUENTIAL LEFT-TO-RIGHT TRACE   (tracer/stages/trace_line.m)
% =========================================================================
% do_floor and xaxis_end_col are (re)computed here because the
% post-processing passes below also read them; start detection inside
% trace_line recomputes xaxis_end_col identically from line1.
do_floor      = isfield(p, 'xaxis_hard_floor') && p.xaxis_hard_floor;
xaxis_end_col = round(ax.line1.point2(1));
ax.do_floor      = do_floor;
ax.xaxis_end_col = xaxis_end_col;

bins   = struct('B_trace', pp.B_trace, 'B_nonsmooth', pp.B_nonsmooth, 'B_sensitive', pp.B_sensitive);
gray   = struct('gray_raw', pp.gray_raw, 'gray_clean', pp.gray_clean, 'gray_norm', pp.gray_norm);
axinfo = struct('xaxis_y', ax.xaxis_y, 'line1', ax.line1, 'origo', ax.origo);
[trace_cols, trace_rows] = trace_line(bins, pp.filtered, gray, axinfo, p);

% =========================================================================
%  POST-PROCESSING PASSES   (tracer/stages/postprocess_trace.m)
% =========================================================================

[trace_cols, trace_rows] = postprocess_trace(trace_cols, trace_rows, pp, ax, p);

% =========================================================================
%  COORDINATE TRANSFORM + SPLINE FIT + OUTPUT   (tracer/stages/fit_output.m)
% =========================================================================
% Normalise a missing x_points to [] so fit_output's
% `nargin >= 2 && ~isempty(x_points)` guard leaves y_points unassigned when
% no query points were requested.
if nargin < 2
    x_points = [];
end
[y_points, axisInfo] = fit_output(trace_cols, trace_rows, ax, x_points, p);

end
