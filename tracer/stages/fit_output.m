function [y_points, axisInfo] = fit_output(trace_cols, trace_rows, ax, x_points, p)
% FIT_OUTPUT  Transform trace to data coords, fit a spline, sample y_points.
%
%   Stage 5 of the digitiser: coordinate transform + smoothing-spline fit
%   + output sampling. Affine-transforms the pixel trace onto the detected
%   (possibly tilted) axes, fits a near-interpolating smoothing spline, and
%   samples it at the requested x-points.
%
%   INPUTS
%     trace_cols, trace_rows  corrected 1xN trace (pixel frame).
%     ax   axis geometry: .origo, .line1 (.point2), .vec2, and the
%          pre-assembled .axisInfo passed straight through.
%     x_points  query x-coordinates in [0,1] (empty => y_points unassigned;
%               the orchestrator normalises a missing x_points to []).
%     p    tracer parameter struct (uses p.spline_smoothing).
%
%   OUTPUTS
%     y_points  sampled curve values in [0,1] at x_points.
%     axisInfo  full-image axis geometry (origin/x_end/y_end/imgSize),
%               assembled in detect_axes and forwarded unchanged.
%
%   EDGE CASES
%     - Points outside [0,1] in x are dropped; y is clamped to [0,1].
%     - `nargin >= 2` below is always true here (5 args); combined with the
%       orchestrator setting x_points=[] when the public call omitted it,
%       an empty x_points leaves y_points unassigned.

% --- Unpack the axis-geometry bundle into locals. axisInfo is forwarded
%     unchanged (assembled in detect_axes). ---
origo    = ax.origo;
line1    = ax.line1;
vec2     = ax.vec2;
axisInfo = ax.axisInfo;

% Default output for the no-x_points / empty-x_points call: the OUTPUT block
% below only assigns y_points inside `if nargin >= 2 && ~isempty(x_points)`,
% so without this init a query-free call (x_points=[]) would throw "Output
% argument y_points not assigned". The x_points-provided path overwrites this.
y_points = [];

j = trace_cols';
i = trace_rows';

% =========================================================================
%  COORDINATE TRANSFORM and SPLINE FIT
% =========================================================================

% Axis vectors from origin to endpoints (in pixel space).
% The affine transform projects each trace point onto these vectors,
% so the coordinate system follows the actual (possibly tilted) axes.
% A point on the x-axis always gets y=0, even if the scan is rotated.
%
% Use sign-corrected vectors for both axes.
% vec2 was computed earlier via get_vector(line2) after setting line2.point1 = origo'.
% For x-axis, compute the same way from the origin to the endpoint.
vec1_full = tracer_utils.get_vector(struct('point1', origo', 'point2', line1.point2));
vec_x = [vec1_full(1); vec1_full(2)];
vec_y = [vec2(1); vec2(2)];

valid_points_transformed = tracer_utils.transform_coordinates(j, i, [], origo, [], [], vec_x, vec_y);

% Clamp trace points to valid [0, 1] range in both axes
valid_points_transformed(2, valid_points_transformed(2,:) < 0) = 0;
valid_points_transformed(2, valid_points_transformed(2,:) > 1) = 1;

% Remove any points with x outside [0, 1] (left of y-axis or right of x-axis end)
x_valid = valid_points_transformed(1,:) >= 0 & valid_points_transformed(1,:) <= 1;
valid_points_transformed = valid_points_transformed(:, x_valid);

curve = fit(valid_points_transformed(1,:)', valid_points_transformed(2,:)', ...
            'smoothingspline', 'smoothingparam', p.spline_smoothing);

% =========================================================================
%  OUTPUT
% =========================================================================

if nargin >= 2 && ~isempty(x_points)
    if max(x_points) > 1 || min(x_points) < 0
        error('x_points must be in range [0, 1]');
    end
    y_points = feval(curve, x_points);
    y_points = max(y_points, 0);
    y_points = min(y_points, 1);
end

end
