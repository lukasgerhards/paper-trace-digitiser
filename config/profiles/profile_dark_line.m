function ov = profile_dark_line()
% PROFILE_DARK_LINE  Starting-point overrides for thick/dark ink traces.
%
%   ov = profile_dark_line()
%
%   For scans where the line is drawn in thick, dark, unambiguous ink
%   (pen/marker) rather than faint pencil. The values below are STARTING
%   POINTS ONLY — they are NOT tuned. Calibrate each against your own scans
%   with diagnose_image and the _extracted.jpeg overlay before trusting the output.
%
%   OUTPUT
%     ov  override struct (merged onto tracer_params() by get_profile).

    ov = struct();

    % Dark ink is unambiguous, so the P1 skeleton rarely lands on grid
    % debris — the B_sensitive cross-check mostly just rejects good points.
    ov.skeleton_crosscheck_enabled = false;  % starting point — calibrate against your scans

    % Dark ink sits far below paper brightness, so a larger darkness gap
    % can be required before a pixel counts as ink (rejects faint noise).
    ov.darkness_threshold = 15;              % starting point — calibrate against your scans

    % Optional: a slightly less sensitive normalized threshold, since dark
    % ink dips well below 1.0 and does not need the aggressive default.
    ov.norm_threshold = 0.985;               % starting point — calibrate against your scans
end
