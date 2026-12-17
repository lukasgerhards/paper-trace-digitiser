function report = calibrate_graph(imgPath, mode)
% CALIBRATE_GRAPH  Inspect ONE sample scan and RECOMMEND a profile/params.
%
%   report = calibrate_graph(imgPath)
%   report = calibrate_graph(imgPath, 'report')   % default: advise only
%   report = calibrate_graph(imgPath, 'write')    % also write a starter profile
%
%   ADVISORY helper for calibrating the digitiser to a NEW graph type.
%   It does NOT run or modify the digitiser: it loads one sample scan,
%   measures a handful of image properties, and prints/returns which
%   tracer_params toggles and thresholds those measurements SUGGEST, plus a
%   single recommended starter profile ('pencil_grid' | 'dark_line' |
%   'no_grid'). Every recommendation is a starting point to verify against
%   your own scans (e.g. with diagnose_image and the _extracted.jpeg
%   overlay) - it is never auto-applied.
%
%   WHAT IT MEASURES (each detection is isolated in try/catch, so one
%   failure degrades that field to [] / 'undetected' rather than crashing):
%     1. Geometry     - raw H x W x C, and whether the raw aspect ratio
%                       matches the default resize/crop (the crop is
%                       graph-specific; a very different aspect warns).
%     2. Red grid     - fraction of red-hued pixels (HSV hue/sat logic
%                       reused from tracer_utils.suppress_red_grid).
%     3. Ink darkness - how far the darkest connected ink components sit
%                       below their local paper background (via
%                       tracer_utils.normalize_local_contrast), classified
%                       'faint pencil' vs 'dark/thick'.
%     4. Axes         - runs the real preprocessing + tracer_utils.find_axes
%                       and reports x/y axis lengths, origin, endpoints.
%     5. Grid lines   - fraction of ink that forms long horizontal/vertical
%                       structures (printed grid), via morphological opening.
%
%   INPUTS
%     imgPath  path (char/string) to a single sample scan (jpeg/png/...).
%     mode     'report' (default) - measure, print, and return the report.
%              'write'            - additionally write an editable starter
%                                   profile to config/profiles/profile_<stem>.m.
%
%   OUTPUT
%     report   struct with sub-structs .geometry .red .ink .axes .grid, plus
%              .recommended_profile (char), .recommended_overrides (struct of
%              overrides vs the tracer_params() defaults),
%              .profile_extra_overrides (overrides beyond the chosen profile),
%              and .written_file ('' unless mode == 'write').
%
%   EDGE CASES
%     - Unreadable imgPath           -> hard error (nothing to calibrate).
%     - Crop/resize failure          -> Cut left empty; detections that need
%                                       it report 'undetected'.
%     - Grayscale (C == 1) image     -> red fraction 0, red suppression off.
%     - Axis detection failure       -> axes.detected = false with a note
%                                       (graph geometry likely differs).
%     - Blank / no ink               -> ink/grid report 'undetected'.
%     - Undetected fields            -> the recommendation falls back to the
%                                       tracer_params() default for that field.

    if nargin < 2 || isempty(mode), mode = 'report'; end
    mode = lower(char(mode));
    if ~ismember(mode, {'report', 'write'})
        error('calibrate_graph:badMode', ...
            'mode must be ''report'' or ''write''; got "%s".', mode);
    end

    p = tracer_params();

    % --- Load the raw image (hard error if unreadable) ---
    try
        I_raw = imread(imgPath);
    catch ME
        error('calibrate_graph:cannotRead', ...
            'Could not read image "%s": %s', imgPath, ME.message);
    end

    [~, stem, ~] = fileparts(char(imgPath));

    report = struct();
    report.image_path = char(imgPath);
    report.mode = mode;
    report.stem = stem;

    % Build the pipeline-domain image (flip -> resize -> crop) exactly as the
    % digitiser does, so the red/ink/grid/axis measurements see what the
    % tracer parameters actually operate on. If the crop fails, downstream
    % detections that need Cut degrade to 'undetected'.
    Cut = [];
    try
        Ip  = flipud(I_raw);
        Ip  = imresize(Ip, p.image_size);
        Cut = imcrop(Ip, p.cropRect);
    catch ME
        warning('calibrate_graph:cropFailed', ...
            'Could not build cropped pipeline image: %s', ME.message);
    end

    % --- Detections (each self-contained, each guarded) ---
    report.geometry = detect_geometry(I_raw, p);
    report.red      = detect_red(Cut, p);
    report.ink      = detect_ink(Cut, p);
    report.axes     = detect_axes_cal(Cut, p);
    report.grid     = detect_grid(Cut, p);

    % --- Recommendation ---
    [profile_name, rec_ov, extra_ov] = decide_profile(report);
    report.recommended_profile     = profile_name;
    report.recommended_overrides   = rec_ov;    % vs base tracer_params() defaults
    report.profile_extra_overrides = extra_ov;  % beyond the chosen profile

    % --- Human-readable block ---
    print_report(report);

    % --- Optional write ---
    report.written_file = '';
    if strcmp(mode, 'write')
        try
            report.written_file = write_starter_profile(stem, rec_ov, profile_name, report.image_path);
            fprintf('\n[write] Starter profile written: %s\n', report.written_file);
        catch ME
            warning('calibrate_graph:writeFailed', ...
                'Could not write starter profile: %s', ME.message);
        end
    end
end


%% ========================================================================
%  DETECTION 1: GEOMETRY
%  ========================================================================
function g = detect_geometry(I_raw, p)
% DETECT_GEOMETRY  Raw size + aspect-ratio match against the default crop.
%   The default pipeline resizes every scan to p.image_size and applies the
%   fixed (graph-specific) p.cropRect. A raw aspect ratio far from the
%   default's implies the crop will cut this scan differently -> warn.
    g = struct('H', [], 'W', [], 'C', [], ...
               'default_image_size', p.image_size, ...
               'default_cropRect', p.cropRect, ...
               'aspect_raw', [], 'aspect_default', [], ...
               'matches_default', [], 'warning', '');
    ASPECT_TOL = 0.15;  % >15% aspect mismatch => crop likely misaligned
    try
        sz = size(I_raw);
        g.H = sz(1);
        g.W = sz(2);
        if numel(sz) >= 3, g.C = sz(3); else, g.C = 1; end
        g.aspect_raw     = g.W / g.H;
        g.aspect_default = p.image_size(2) / p.image_size(1);  % cols/rows
        rel = abs(g.aspect_raw - g.aspect_default) / g.aspect_default;
        g.matches_default = rel <= ASPECT_TOL;
        if ~g.matches_default
            g.warning = sprintf(['raw aspect %.3f differs from default %.3f by %.0f%% ' ...
                '- the fixed cropRect is graph-specific and may cut this scan wrong'], ...
                g.aspect_raw, g.aspect_default, 100*rel);
        end
    catch ME
        g.warning = sprintf('geometry detection failed: %s', ME.message);
    end
end


%% ========================================================================
%  DETECTION 2: RED GRID
%  ========================================================================
function r = detect_red(Cut, p)
% DETECT_RED  Fraction of red-hued pixels (HSV hue/sat logic mirrored from
%   tracer_utils.suppress_red_grid). High fraction => keep red suppression;
%   ~0 => suggest turning it off.
    r = struct('fraction', [], 'present', [], ...
               'suggest_red_suppress_enabled', [], 'note', '');
    RED_PRESENT_FRAC = 0.010;  % >=1%  red-hued pixels => red grid clearly present
    RED_ABSENT_FRAC  = 0.002;  % <0.2% red-hued pixels => effectively no red grid
    try
        if isempty(Cut)
            r.note = 'undetected (no cropped image)';
            return;
        end
        if size(Cut, 3) ~= 3
            r.fraction = 0;
            r.present = false;
            r.suggest_red_suppress_enabled = false;
            r.note = 'grayscale image - no colour channels, red grid impossible';
            return;
        end
        % --- hue/saturation logic mirrored from suppress_red_grid ---
        hsv = rgb2hsv(Cut);
        Hh  = hsv(:,:,1);
        Ss  = hsv(:,:,2);
        red_mask = (Hh < p.red_hue_range(1) | Hh > p.red_hue_range(2)) ...
                   & Ss > p.red_sat_min;
        r.fraction = sum(red_mask(:)) / numel(red_mask);
        r.present  = r.fraction >= RED_PRESENT_FRAC;
        % Keep suppression on unless red is essentially absent (safer default).
        r.suggest_red_suppress_enabled = r.fraction >= RED_ABSENT_FRAC;
        if r.fraction >= RED_ABSENT_FRAC && r.fraction < RED_PRESENT_FRAC
            r.note = 'ambiguous red content - keeping suppression on is safer';
        end
    catch ME
        r.note = sprintf('red detection failed: %s', ME.message);
    end
end


%% ========================================================================
%  DETECTION 3: INK DARKNESS / CONTRAST
%  ========================================================================
function ink = detect_ink(Cut, p)
% DETECT_INK  How far the darkest ink sits below its local paper background.
%   Builds an ink mask with tracer_utils.normalize_local_contrast (paper->1,
%   ink<1), keeps the substantial connected components, and measures each
%   component's mean intensity gap (0-255) below a 21x21 median background -
%   the same background style the tracer's ink test uses. Classifies the ink
%   'faint pencil' vs 'dark/thick' and suggests a darkness_threshold band.
    ink = struct('typical_dip', [], 'darkest_dip', [], 'n_components', [], ...
                 'class', 'undetected', ...
                 'suggest_darkness_threshold', [], ...
                 'suggest_darkness_band', [], 'note', '');
    FAINT_MAX = 30;  % typical dip below this (0-255) => faint pencil
    DARK_MIN  = 60;  % typical dip above this => dark/thick ink
    try
        if isempty(Cut)
            ink.note = 'undetected (no cropped image)';
            return;
        end
        if size(Cut, 3) == 3
            gray = rgb2gray(Cut);
        else
            gray = Cut;
        end
        grayd = double(gray);

        % Local paper background + darkness gap (positive where darker).
        local_bg  = medfilt2(grayd, [21 21], 'symmetric');
        dark_diff = local_bg - grayd;

        % Ink mask via the shared local-contrast normalization; drop noise/
        % dots with the same area filter the trace binary uses.
        I_norm   = tracer_utils.normalize_local_contrast(gray, p.norm_sigma);
        ink_mask = I_norm < p.norm_threshold;
        ink_mask = bwareaopen(ink_mask, p.binarise_min_area_trace);

        if ~any(ink_mask(:))
            ink.note = 'no ink components above the area threshold';
            return;
        end

        % Darkest connected components: mean dip per component.
        CC    = bwconncomp(ink_mask);
        stats = regionprops(CC, dark_diff, 'MeanIntensity');
        comp_dips = [stats.MeanIntensity];
        ink.n_components = numel(comp_dips);
        ink.typical_dip  = median(comp_dips);
        ink.darkest_dip  = local_pct(comp_dips, 90);

        if ink.typical_dip < FAINT_MAX
            ink.class = 'faint pencil';
            ink.suggest_darkness_threshold = 5;    % tracer_params default
            ink.suggest_darkness_band = [4 8];
        elseif ink.typical_dip > DARK_MIN
            ink.class = 'dark/thick';
            ink.suggest_darkness_threshold = 15;   % profile_dark_line value
            ink.suggest_darkness_band = [12 20];
        else
            ink.class = 'moderate';
            ink.suggest_darkness_threshold = 10;
            ink.suggest_darkness_band = [8 12];
        end
    catch ME
        ink.note = sprintf('ink detection failed: %s', ME.message);
    end
end


%% ========================================================================
%  DETECTION 4: AXES
%  ========================================================================
function ax = detect_axes_cal(Cut, p)
% DETECT_AXES_CAL  Run the real preprocessing + tracer_utils.find_axes and
%   report x/y axis lengths, origin, and endpoints. Flags lengths that
%   deviate strongly from the expected default-graph lengths (geometry may
%   differ). On failure, axes.detected = false with an explanatory note.
    ax = struct('detected', false, 'origin', [], ...
                'x_len', [], 'y_len', [], ...
                'x_endpoints', [], 'y_endpoints', [], ...
                'x_expected_len', p.xaxis_expected_len, ...
                'y_expected_len', p.yaxis_expected_len, 'note', '');
    AXIS_LEN_TOL = 0.15;  % >15% off expected => flag geometry difference
    try
        if isempty(Cut)
            ax.note = 'undetected (no cropped image)';
            return;
        end
        [~, ~, ~, B_axes] = tracer_utils.preprocess(Cut, p.image_size, p);
        [line1, line2] = tracer_utils.find_axes(B_axes, p);
        eq1 = tracer_utils.get_line_equation(line1);
        eq2 = tracer_utils.get_line_equation(line2);
        origo = tracer_utils.find_intersection(eq1, eq2);

        ax.detected    = true;
        ax.origin      = origo(:)';                        % [x y]
        ax.x_len       = norm(line1.point2 - line1.point1);
        ax.y_len       = norm(line2.point2 - line2.point1);
        ax.x_endpoints = [line1.point1; line1.point2];     % [x1 y1; x2 y2]
        ax.y_endpoints = [line2.point1; line2.point2];

        notes = {};
        if p.xaxis_expected_len > 0
            relx = abs(ax.x_len - p.xaxis_expected_len) / p.xaxis_expected_len;
            if relx > AXIS_LEN_TOL
                notes{end+1} = sprintf('x-axis %.0fpx vs expected %.0fpx (%.0f%% off)', ...
                    ax.x_len, p.xaxis_expected_len, 100*relx);
            end
        end
        if p.yaxis_expected_len > 0
            rely = abs(ax.y_len - p.yaxis_expected_len) / p.yaxis_expected_len;
            if rely > AXIS_LEN_TOL
                notes{end+1} = sprintf('y-axis %.0fpx vs expected %.0fpx (%.0f%% off)', ...
                    ax.y_len, p.yaxis_expected_len, 100*rely);
            end
        end
        if ~isempty(notes)
            ax.note = ['geometry differs from default: ' strjoin(notes, '; ')];
        end
    catch ME
        ax.detected = false;
        ax.note = sprintf(['axis detection FAILED (%s) - graph ' ...
            'placement/geometry may differ from the default'], ME.message);
    end
end


%% ========================================================================
%  DETECTION 5: GRID LINES
%  ========================================================================
function gridinfo = detect_grid(Cut, p)
% DETECT_GRID  Fraction of ink that forms long horizontal/vertical structure.
%   Morphologically opens a dark-pixel binary with a line strel of length
%   p.grid_suppress_length (the same length the suppressor uses). A printed
%   grid produces many full-width/height runs => high fraction; a lone
%   hand-drawn line rarely stays dead-straight that long => low fraction.
    gridinfo = struct('pixel_count', [], 'ink_pixel_count', [], 'fraction', [], ...
                      'present', [], 'suggest_grid_suppress_enabled', [], 'note', '');
    GRID_PRESENT_FRAC = 0.05;  % >=5% of ink is long-straight structure => grid
    try
        if isempty(Cut)
            gridinfo.note = 'undetected (no cropped image)';
            return;
        end
        if size(Cut, 3) == 3
            gray = rgb2gray(Cut);
        else
            gray = Cut;
        end
        I_norm = tracer_utils.normalize_local_contrast(gray, p.norm_sigma);
        B = I_norm < p.norm_threshold;
        B = bwareaopen(B, p.binarise_min_area_trace);
        ink_px = sum(B(:));
        if ink_px == 0
            gridinfo.note = 'no dark structure found';
            return;
        end
        len  = p.grid_suppress_length;
        se_h = strel('line', len, 0);
        se_v = strel('line', len, 90);
        grid_mask = imopen(B, se_h) | imopen(B, se_v);

        gridinfo.pixel_count     = sum(grid_mask(:));
        gridinfo.ink_pixel_count = ink_px;
        gridinfo.fraction        = gridinfo.pixel_count / ink_px;
        gridinfo.present         = gridinfo.fraction >= GRID_PRESENT_FRAC;
        gridinfo.suggest_grid_suppress_enabled = gridinfo.present;
    catch ME
        gridinfo.note = sprintf('grid detection failed: %s', ME.message);
    end
end


%% ========================================================================
%  RECOMMENDATION LOGIC
%  ========================================================================
function [profile_name, rec_ov, extra_ov] = decide_profile(report)
% DECIDE_PROFILE  Turn the measurements into a recommended starter profile
%   plus two override sets:
%     rec_ov   - recommendations that DIFFER from tracer_params() defaults
%                (a standalone override set for a starter profile file).
%     extra_ov - recommendations that DIFFER from the chosen profile
%                (what still needs setting on top of that profile).
%
%   Profile choice:
%     no grid present (no red + no grid lines) -> 'no_grid'
%     dark/thick ink                           -> 'dark_line'
%     otherwise                                -> 'pencil_grid' (default)
%   Undetected measurements fall back to the base default for that field.
    base = tracer_params();

    % --- Gather recommendations, defaulting to base where undetected ---
    if ~isempty(report.red.suggest_red_suppress_enabled)
        red_on = report.red.suggest_red_suppress_enabled;
    else
        red_on = base.red_suppress_enabled;
    end
    if ~isempty(report.grid.suggest_grid_suppress_enabled)
        grid_on = report.grid.suggest_grid_suppress_enabled;
    else
        grid_on = base.grid_suppress_enabled;
    end
    is_dark = strcmp(report.ink.class, 'dark/thick');
    if ~isempty(report.ink.suggest_darkness_threshold)
        dark_thr = report.ink.suggest_darkness_threshold;
    else
        dark_thr = base.darkness_threshold;
    end

    % --- Full recommended override set (every field we have an opinion on) ---
    rec_full = struct();
    rec_full.red_suppress_enabled  = red_on;
    rec_full.grid_suppress_enabled = grid_on;
    % Grid dots travel with printed grids; tie dot removal to grid presence.
    rec_full.dot_removal_enabled   = grid_on;
    rec_full.darkness_threshold    = dark_thr;
    if is_dark
        % Dark ink: the skeleton is unambiguous, so the B_sensitive
        % cross-check mostly rejects good points; and a less-sensitive
        % normalized threshold suffices (mirrors profile_dark_line).
        rec_full.skeleton_crosscheck_enabled = false;
        rec_full.norm_threshold = 0.985;
    else
        rec_full.skeleton_crosscheck_enabled = base.skeleton_crosscheck_enabled;
        rec_full.norm_threshold = base.norm_threshold;
    end

    % --- Choose the single closest starter profile ---
    grid_present = red_on || grid_on;
    if ~grid_present
        profile_name = 'no_grid';
    elseif is_dark
        profile_name = 'dark_line';
    else
        profile_name = 'pencil_grid';
    end

    % --- Diffs ---
    rec_ov   = diff_struct(rec_full, base);
    prof_ov  = feval(['profile_' profile_name]);
    prof_p   = apply_overrides(base, prof_ov);
    extra_ov = diff_struct(rec_full, prof_p);
end


%% ========================================================================
%  HUMAN-READABLE REPORT
%  ========================================================================
function print_report(report)
% PRINT_REPORT  Print one "measured <X> = <value> -> suggests <param> = <value>"
%   line per detection, then the recommended profile + any extra overrides.
    fprintf('\n====== CALIBRATION: %s ======\n', report.stem);

    % Geometry
    g = report.geometry;
    if ~isempty(g.H)
        fprintf('measured raw size          = %dx%dx%d (HxWxC)  ->  default resize p.image_size = [%d %d]\n', ...
            g.H, g.W, g.C, g.default_image_size(1), g.default_image_size(2));
        fprintf('measured aspect (W/H)      = %.3f  ->  default aspect = %.3f  (%s)\n', ...
            g.aspect_raw, g.aspect_default, ternary(g.matches_default, 'match', 'MISMATCH'));
        if ~isempty(g.warning), fprintf('  ! %s\n', g.warning); end
    else
        fprintf('measured raw size          = undetected  (%s)\n', g.warning);
    end

    % Red grid
    r = report.red;
    if ~isempty(r.fraction)
        fprintf('measured red-hue fraction  = %.4f  ->  suggests red_suppress_enabled = %s\n', ...
            r.fraction, tf(r.suggest_red_suppress_enabled));
        if ~isempty(r.note), fprintf('  ~ %s\n', r.note); end
    else
        fprintf('measured red-hue fraction  = undetected  (%s)\n', r.note);
    end

    % Ink darkness
    ink = report.ink;
    if ~isempty(ink.typical_dip)
        fprintf('measured ink dip (typical) = %.1f  (darkest %.1f, %d comps) [0-255]  ->  looks "%s"\n', ...
            ink.typical_dip, ink.darkest_dip, ink.n_components, ink.class);
        fprintf('                             ->  suggests darkness_threshold = %d  (band %d-%d)\n', ...
            ink.suggest_darkness_threshold, ink.suggest_darkness_band(1), ink.suggest_darkness_band(2));
    else
        fprintf('measured ink dip           = undetected  (%s)\n', ink.note);
    end

    % Axes
    ax = report.axes;
    if ax.detected
        fprintf('measured x-axis length     = %.0f px (expected %.0f)  ->  origin (%.0f,%.0f)\n', ...
            ax.x_len, ax.x_expected_len, ax.origin(1), ax.origin(2));
        fprintf('measured y-axis length     = %.0f px (expected %.0f)\n', ...
            ax.y_len, ax.y_expected_len);
        if ~isempty(ax.note), fprintf('  ! %s\n', ax.note); end
    else
        fprintf('measured axes              = undetected  (%s)\n', ax.note);
    end

    % Grid lines
    gridinfo = report.grid;
    if ~isempty(gridinfo.fraction)
        fprintf('measured grid-line frac    = %.3f  (%d/%d ink px long-straight)  ->  suggests grid_suppress_enabled = %s\n', ...
            gridinfo.fraction, gridinfo.pixel_count, gridinfo.ink_pixel_count, ...
            tf(gridinfo.suggest_grid_suppress_enabled));
    else
        fprintf('measured grid-line frac    = undetected  (%s)\n', gridinfo.note);
    end

    % Recommendation
    fprintf('\n-> RECOMMENDED PROFILE: %s\n', report.recommended_profile);
    ex = report.profile_extra_overrides;
    fn = fieldnames(ex);
    if isempty(fn)
        fprintf('   (no overrides needed beyond the %s profile)\n', report.recommended_profile);
    else
        fprintf('   overrides beyond %s:\n', report.recommended_profile);
        for k = 1:numel(fn)
            fprintf('     %s = %s\n', fn{k}, val2str(ex.(fn{k})));
        end
    end
    fprintf('   (ADVISORY only - verify against your scans before trusting output)\n');
    fprintf('==================================================\n');
end


%% ========================================================================
%  WRITE STARTER PROFILE
%  ========================================================================
function outpath = write_starter_profile(stem, rec_ov, profile_name, imgPath)
% WRITE_STARTER_PROFILE  Write config/profiles/profile_<stem>.m with the
%   recommended overrides as an editable starter, each line commented
%   "auto-suggested by calibrate_graph - verify against your scans".
    safe = regexprep(stem, '[^A-Za-z0-9_]', '_');
    if isempty(safe) || ~isletter(safe(1))
        safe = ['s_' safe];
    end
    fnname = ['profile_' safe];

    root   = fileparts(fileparts(mfilename('fullpath')));  % project root
    outdir = fullfile(root, 'config', 'profiles');
    if exist(outdir, 'dir') ~= 7
        error('calibrate_graph:noProfileDir', 'Profile directory not found: %s', outdir);
    end
    outpath = fullfile(outdir, [fnname '.m']);

    fid = fopen(outpath, 'w');
    if fid < 0
        error('calibrate_graph:cannotOpen', 'Could not open %s for writing.', outpath);
    end
    cleaner = onCleanup(@() fclose(fid)); %#ok<NASGU>

    fn = fieldnames(rec_ov);

    fprintf(fid, 'function ov = %s()\n', fnname);
    fprintf(fid, '%% %s  Auto-suggested starter profile for a new graph type.\n', upper(fnname));
    fprintf(fid, '%%\n');
    fprintf(fid, '%%   ov = %s()\n', fnname);
    fprintf(fid, '%%\n');
    fprintf(fid, '%%   Generated by calibrate_graph from sample scan:\n');
    fprintf(fid, '%%     %s\n', imgPath);
    fprintf(fid, '%%   Closest built-in profile: %s.\n', profile_name);
    fprintf(fid, '%%\n');
    fprintf(fid, '%%   These are SUGGESTIONS, not tuned values. Verify every one against\n');
    fprintf(fid, '%%   your own scans (e.g. with diagnose_image and the _extracted.jpeg overlay) before\n');
    fprintf(fid, '%%   trusting the digitiser output. To use, merge onto the defaults:\n');
    fprintf(fid, '%%     p = apply_overrides(tracer_params(), %s());\n', fnname);
    fprintf(fid, '%%   or add ''%s'' to get_profile''s valid-name list.\n', safe);
    fprintf(fid, '%%\n');
    fprintf(fid, '%%   OUTPUT\n');
    fprintf(fid, '%%     ov  override struct (merged onto tracer_params() defaults).\n');
    fprintf(fid, '\n');
    fprintf(fid, '    ov = struct();\n');
    if isempty(fn)
        fprintf(fid, '\n');
        fprintf(fid, '    %% calibrate_graph found no differences from the tracer_params()\n');
        fprintf(fid, '    %% defaults (the pencil_grid profile). Nothing to override.\n');
    else
        fprintf(fid, '\n');
        for k = 1:numel(fn)
            fprintf(fid, '    ov.%s = %s;  %% auto-suggested by calibrate_graph - verify against your scans\n', ...
                fn{k}, val2literal(rec_ov.(fn{k})));
        end
    end
    fprintf(fid, 'end\n');
end


%% ========================================================================
%  SMALL HELPERS
%  ========================================================================
function d = diff_struct(a, ref)
% DIFF_STRUCT  Fields of A whose value differs from REF (or is absent in REF).
    d = struct();
    fn = fieldnames(a);
    for k = 1:numel(fn)
        f = fn{k};
        if ~isfield(ref, f) || ~isequal(a.(f), ref.(f))
            d.(f) = a.(f);
        end
    end
end

function q = local_pct(v, pct)
% LOCAL_PCT  Percentile via linear interpolation on sorted data (no
%   Statistics toolbox dependency). PCT in [0,100].
    v = sort(v(:));
    n = numel(v);
    if n == 0, q = NaN; return; end
    if n == 1, q = v(1); return; end
    rank = pct/100 * (n - 1) + 1;
    lo   = floor(rank);
    hi   = ceil(rank);
    frac = rank - lo;
    q = v(lo) * (1 - frac) + v(hi) * frac;
end

function s = tf(b)
% TF  Format a logical toggle for printing.
    if isempty(b)
        s = 'undetected';
    elseif b
        s = 'true';
    else
        s = 'false';
    end
end

function s = ternary(cond, a, b)
% TERNARY  Inline conditional string select.
    if cond, s = a; else, s = b; end
end

function s = val2str(v)
% VAL2STR  Human-readable value for the printed report.
    if islogical(v)
        s = tf(v);
    elseif isnumeric(v)
        s = num2str(v);
    elseif ischar(v)
        s = v;
    else
        s = '<value>';
    end
end

function s = val2literal(v)
% VAL2LITERAL  MATLAB source literal for the written profile file.
    if islogical(v)
        if v, s = 'true'; else, s = 'false'; end
    elseif isnumeric(v) && isscalar(v)
        s = num2str(v, '%g');
    elseif isnumeric(v)
        s = ['[' strtrim(num2str(v(:).', '%g ')) ']'];
    elseif ischar(v)
        s = ['''' v ''''];
    else
        s = '[]';
    end
end
