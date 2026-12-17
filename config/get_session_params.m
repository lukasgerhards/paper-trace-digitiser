function params = get_session_params(layout)
% GET_SESSION_PARAMS  Return the x-axis timing layout for a graph.
%
%   params = get_session_params()            % 'default' layout
%   params = get_session_params('default')
%
%   Returns a struct with:
%     .x_range        : 1000 linearly spaced query points in [0, 1]
%     .sessionMinutes : total duration covered by the x-axis, in minutes
%     .tickTimes      : x-axis tick positions in minutes (informational)
%     .holdTimes      : optional marker positions in minutes (informational)
%
%   The digitised output is always 1000 points on a normalised [0, 1]
%   x-axis; multiply by sessionMinutes to convert to minutes. Add a new
%   case below to describe your own graph layout.

    if nargin < 1 || isempty(layout)
        layout = 'default';
    end

    params.x_range = linspace(0, 1, 1000);

    switch lower(layout)
        case 'default'
            params.sessionMinutes = 60;
            params.tickTimes = 0:5:60;
            params.holdTimes = [];
        otherwise
            error('get_session_params:unknownLayout', ...
                'Unknown layout "%s". Use ''default'' or add a case.', layout);
    end
end
