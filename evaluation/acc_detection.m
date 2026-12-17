function resultsData = acc_detection(rootDir, sessionType)
% ACC_DETECTION  Detect which graph images have poorly traced digitisations.
% Returns a struct array of results for batch CSV compilation.

% =========================================================================
%  DEFAULTS & CONFIGURATION
% =========================================================================
if nargin < 1 || isempty(rootDir)
    error('acc_detection:noFolder', 'Give the folder of scans to check as the first argument.');
end
if nargin < 2 || isempty(sessionType)
    sessionType = 'default';
end

check_radius = 6;
min_run_to_flag = 50;
max_unsupported_fraction = 0.25; % 25% margin

% =========================================================================
%  SETUP
% =========================================================================
tp = tracer_params(); 
params = get_session_params(sessionType);

allFiles = dir(fullfile(rootDir, '*.jpeg'));
if isempty(allFiles)
    allFiles = dir(fullfile(rootDir, '*.jpg'));
end

imageFiles = allFiles(~contains({allFiles.name}, '_extracted'));
resultsData = struct('Folder', {}, 'File', {}, 'Unsupported_Percentage', {}, 'Longest_Gap', {}, 'Status', {});

if isempty(imageFiles)
    fprintf('No images found in: %s\n', rootDir);
    return;
end

[~, folderName] = fileparts(rootDir);

for k = 1:length(imageFiles)
    imgPath = fullfile(rootDir, imageFiles(k).name);
    [~, fileName, ~] = fileparts(imageFiles(k).name);
    
    try
        [arr, axisInfo] = digitize_graph(imgPath, params.x_range);
        result = check_trace_support(imgPath, arr, params.x_range, axisInfo, tp, check_radius);
        
        is_flagged = (result.longest_unsupported_run >= min_run_to_flag) || ...
                     (result.unsupported_fraction >= max_unsupported_fraction);
                 
        if is_flagged
            status = 'FLAGGED';
        else
            status = 'OK';
        end
        
        % Save to results struct
        unsupp_pct = round(result.unsupported_fraction * 100, 1);
        resultsData(end+1) = struct('Folder', folderName, 'File', [fileName, '.jpeg'], ...
            'Unsupported_Percentage', unsupp_pct, 'Longest_Gap', result.longest_unsupported_run, 'Status', status);
            
        fprintf('  [%2d/%d] %-25s %s  (unsupported: %4.1f%%, longest run: %3d)\n', ...
            k, length(imageFiles), [fileName '.jpeg'], status, unsupp_pct, result.longest_unsupported_run);
            
    catch ME
        fprintf('  [%2d/%d] %-25s ERROR: %s\n', k, length(imageFiles), [fileName '.jpeg'], ME.message);
        resultsData(end+1) = struct('Folder', folderName, 'File', [fileName, '.jpeg'], ...
            'Unsupported_Percentage', NaN, 'Longest_Gap', NaN, 'Status', ['ERROR: ', ME.message]);
    end
end
end
% check_trace_support() is in evaluation/check_trace_support.m