function pp = preprocess_image(Cut, p)
% PREPROCESS_IMAGE  Stage 1 of the digitiser: binarise a cropped graph scan
%   into the tracer's binary layers.
%
%   Converts the cropped (flipped/resized) scan into the binary trace layers
%   and the axis-detection binary that the rest of the pipeline consumes.
%
%   INPUTS
%     Cut   cropped (flipped/resized) source image (grayscale or RGB).
%     p     tracer parameter struct (tracer_params()).
%
%   OUTPUT
%     pp    struct bundle with fields:
%             .B_trace, .B_nonsmooth, .B_sensitive  (binary trace layers)
%             .B_axes                                (axis-detection binary)
%             .pad                                   (preprocess crop pad)
%
%   EDGE CASES
%     - Handles both RGB (size(Cut,3)==3) and grayscale inputs.
%     - Optional red-grid suppression gated on p.red_suppress_enabled.

% --- Unpack parameter fields into the locals the stage body uses. ---
image_size = p.image_size;

% =========================================================================
%  PREPROCESS to BINARY
% =========================================================================

[B_trace, B_nonsmooth, pad, B_axes] = tracer_utils.preprocess(Cut, image_size, p);

% --- Sensitive fallback binary ---
if size(Cut, 3) == 3
    if isfield(p, 'red_suppress_enabled') && p.red_suppress_enabled
        Cut_clean = tracer_utils.suppress_red_grid(Cut, p);
        gray_sensitive = rgb2gray(Cut_clean);
    else
        gray_sensitive = rgb2gray(Cut);
    end
    gray_sensitive = imadjust(gray_sensitive, p.sensitive_contrast, [0 1]);
else
    gray_sensitive = imadjust(Cut, p.sensitive_contrast, [0 1]);
end
pad_s = round(p.pad_fraction * min(size(gray_sensitive, 1), size(gray_sensitive, 2)));
I_sens = gray_sensitive(pad_s:end-pad_s, pad_s:end-pad_s);
I_sens = imresize(I_sens, image_size);
I_sens = tracer_utils.remove_grid_dots(I_sens, p);

T_sens = adaptthresh(I_sens, p.adapt_sensitivity, ...
    'ForegroundPolarity', 'dark', ...
    'Statistic', 'gaussian', ...
    'NeighborhoodSize', p.adapt_neighborhood);
B_sensitive = ~imbinarize(I_sens, T_sens);
B_sensitive = bwareaopen(B_sensitive, p.sensitive_min_area);
B_sensitive = tracer_utils.suppress_grid_lines(B_sensitive, p);

% --- Pack outputs into the preprocess bundle. ---
pp = struct();
pp.B_trace     = B_trace;
pp.B_nonsmooth = B_nonsmooth;
pp.B_sensitive = B_sensitive;
pp.B_axes      = B_axes;
pp.pad         = pad;
end
