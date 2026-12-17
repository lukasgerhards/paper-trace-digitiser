function ov = profile_pencil_grid()
% PROFILE_PENCIL_GRID  Default pencil-on-grid settings.
%
%   ov = profile_pencil_grid()
%
%   Returns an EMPTY override struct, so the base tracer_params() defaults
%   are used as-is. This is the default behaviour for hand-drawn pencil
%   lines on printed grid paper. Do not add overrides here — this profile
%   must reproduce tracer_params() exactly.
%
%   OUTPUT
%     ov  empty struct() (no overrides).

    ov = struct();
end
