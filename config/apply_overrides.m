function p = apply_overrides(p, ov)
% APPLY_OVERRIDES  Overwrite fields of a params struct with an override struct.
%
%   p = apply_overrides(p, ov)
%
%   Copies every field present in OV onto P (overwriting), leaving all
%   other fields of P untouched. This is how a PARTIAL override struct (or
%   a named profile's overrides) is merged onto the full tracer_params()
%   defaults, so downstream stages always see every field.
%
%   INPUTS
%     p   base parameter struct (typically tracer_params()).
%     ov  override struct. Any subset of p's fields (or new fields). An
%         empty struct() applies nothing (p returned unchanged).
%
%   OUTPUT
%     p   base struct with ov's fields overwritten.
%
%   EDGE CASES
%     - ov = struct() (no fields)  -> p returned unchanged.
%     - ov contains a field not in p -> it is added (caller's choice).
%     - ov not a struct            -> errors clearly.

    if ~isstruct(ov)
        error('apply_overrides:badOverride', ...
              'Override argument must be a struct; got %s.', class(ov));
    end

    fn = fieldnames(ov);
    for k = 1:numel(fn)
        p.(fn{k}) = ov.(fn{k});
    end
end
