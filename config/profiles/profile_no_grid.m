function ov = profile_no_grid()
% PROFILE_NO_GRID  Overrides for gridless / plain paper (no printed grid).
%
%   ov = profile_no_grid()
%
%   When the source paper has NO printed grid lines or grid dots, the
%   grid-removal machinery has nothing to remove and can only risk eating
%   genuine line pixels. This profile turns those stages off. The line
%   itself is still traced normally.
%
%   OUTPUT
%     ov  override struct (merged onto tracer_params() by get_profile).

    ov = struct();

    % No printed grid lines -> skip morphological grid-line suppression.
    ov.grid_suppress_enabled = false;  % starting point — calibrate against your scans

    % No grid dots -> skip pre-threshold grid-dot removal.
    ov.dot_removal_enabled = false;    % starting point — calibrate against your scans

    % No red grid -> skip red-grid suppression.
    ov.red_suppress_enabled = false;   % starting point — calibrate against your scans
end
