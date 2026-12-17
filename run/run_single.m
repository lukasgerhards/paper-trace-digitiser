%% run_single.m — Digitise every graph image in one folder
% =========================================================================
% Set imageDir below, then run. Outputs go into the SAME folder as the
% input images: <name>.txt (1000 y-values) and <name>_extracted.jpeg.
% =========================================================================

clear; clc;
run(fullfile(fileparts(mfilename('fullpath')), '..', 'setup_paths.m'));

%% ========================= USER SETTINGS ================================

imageDir = fullfile(pwd, 'my_scans');   % folder containing *.jpeg scans
layout   = 'default';                    % x-axis layout, see get_session_params.m

%% ========================= RUN ==========================================

params = get_session_params(layout);
assert(isfolder(imageDir), 'Folder not found: %s', imageDir);

images = dir(fullfile(imageDir, '*.jpeg'));
images = images(~endsWith({images.name}, '_extracted.jpeg'));

if isempty(images)
    fprintf('No JPEG images found in: %s\n', imageDir);
    return;
end

fprintf('Found %d image(s) in %s\n', length(images), imageDir);

for k = 1:length(images)
    imgPath = fullfile(imageDir, images(k).name);
    fprintf('[%d/%d] %s\n', k, length(images), images(k).name);
    try
        process_one_image(imgPath, imageDir, params);
    catch ME
        fprintf('  ERROR: %s\n', ME.message);
    end
end

fprintf('Done.\n');
