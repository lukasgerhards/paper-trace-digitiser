function p = get_profile(name)
% GET_PROFILE  Load base tracer params and apply a named profile's overrides.
%
%   p = get_profile(name)
%
%   Starts from the full tracer_params() defaults and overlays the overrides
%   returned by the named profile function (profile_<name>.m), so the result
%   is always a COMPLETE parameter struct with every field populated.
%
%   INPUTS
%     name  profile name (char or string). One of:
%             'pencil_grid' — pencil-on-grid default (no overrides)
%             'dark_line'   — starting points for thick/dark ink
%             'no_grid'     — gridless / plain paper
%
%   OUTPUT
%     p     complete tracer parameter struct (defaults + profile overrides).
%
%   EDGE CASES
%     - Unknown / non-char name -> errors listing the valid names.

    valid = {'pencil_grid', 'dark_line', 'no_grid'};

    if nargin < 1 || ~(ischar(name) || (isstring(name) && isscalar(name)))
        error('get_profile:badName', ...
              'Profile name must be a char/string. Valid names: %s.', ...
              strjoin(valid, ', '));
    end
    name = char(name);

    if ~ismember(name, valid)
        error('get_profile:unknownProfile', ...
              'Unknown profile "%s". Valid names: %s.', ...
              name, strjoin(valid, ', '));
    end

    p  = tracer_params();
    ov = feval(['profile_' name]);
    p  = apply_overrides(p, ov);
end
