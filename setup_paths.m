function setup_paths()
% SETUP_PATHS  Add all project subfolders to the MATLAB path.
%   Call this at the top of any entry-point script.

    projectRoot = fileparts(mfilename('fullpath'));
    addpath(fullfile(projectRoot, 'config'));
    addpath(fullfile(projectRoot, 'config', 'profiles'));
    addpath(fullfile(projectRoot, 'tracer'));
    addpath(fullfile(projectRoot, 'tracer', 'stages'));
    addpath(fullfile(projectRoot, 'image'));
    addpath(fullfile(projectRoot, 'evaluation'));
    addpath(fullfile(projectRoot, 'batch'));
    addpath(fullfile(projectRoot, 'calibration'));
    addpath(fullfile(projectRoot, 'utils'));
    addpath(fullfile(projectRoot, 'run'));
end
