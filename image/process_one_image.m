function process_one_image(imgPath, outputDir, params)
% PROCESS_ONE_IMAGE  Digitise one graph scan image and save outputs.
%
%   process_one_image(IMGPATH, OUTPUTDIR, PARAMS)
    assert(isfile(imgPath), 'Image not found: %s', imgPath);
    if ~isfolder(outputDir)
        mkdir(outputDir);
    end
    [~, fileName, ~] = fileparts(imgPath);
    outputTextFile    = fullfile(outputDir, [fileName, '.txt']);
    outputFigureFile  = fullfile(outputDir, [fileName, '_extracted.jpeg']);
    % Digitise -- now returns detected axis geometry too
    [arr, axisInfo] = digitize_graph(imgPath, params.x_range);
    % Validate
    if isempty(arr)
        warning('Digitiser returned empty for: %s', imgPath);
        return;
    end
    nanFrac = sum(isnan(arr)) / numel(arr);
    if nanFrac > 0.5
        warning('Digitiser returned %.0f%% NaNs for: %s', nanFrac*100, imgPath);
    end
    % Save digitised values
    writematrix(arr, outputTextFile);
    % Build, save, close figure
    fig = make_figure(params.x_range, arr, params, fileName, imgPath, axisInfo);
    try
        saveas(fig, outputFigureFile);
    catch ME_fig
        warning('Failed to save figure for %s: %s', fileName, ME_fig.message);
    end
    close(fig);
    fprintf('  Processed: %s\n', fileName);
end