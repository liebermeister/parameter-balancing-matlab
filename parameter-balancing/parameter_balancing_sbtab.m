function [network, r, r_orig, kinetic_data, r_samples, parameter_prior, r_mean, r_std, r_geom_mean, r_geom_std, task, result, r_min, r_max] = parameter_balancing_sbtab(model_file, data_file, pb_options)

% PARAMETER_BALANCING_SBTAB - Wrapper function for parameter balancing 
%
%  [network, r, r_orig, kinetic_data, r_samples, parameter_prior, r_mean, r_std, r_geom_mean, r_geom_std, task, result] = parameter_balancing_sbtab(model_file, data_file, pb_options)
%
% Wrapper function for parameter balancing, with filenames (for model and data) as input arguments
%  o reads input data (model, priors, kinetic and metabolic data) from SBtab files (the SBtab model file can be replaced by an SBML file)
%  o runs parameter balancing (without and with concentration data)
% 
% Function arguments:
%  model_file:           SBtab or SBML model filename; files with ".xml" extension are assumed to be SBML, otherwise SBtab;
%                        alternatively, an SBtab document object (with tables Reaction and Compound) or a network struct
%  data_file:            SBtab data file (kinetic and other constants), or SBtab table object, or SBtab document
%                        object (table chosen by option data_table_id, otherwise the first table of type Quantity);
%                        or a cell array of these
%  pb_options:           (optional) struct with settings for parameter balancing; for default values, see 'parameter_balancing_options'
%  pb_options.parameter_prior_file:        File with parameter priors (optional)
%  pb_options.use_python_version_defaults  Flag - use same default settings as in the python version
%
% Output data structures of data type 'kinetics' 
%  r            posterior mode (considering constraints)
%  r_orig       original values
%  r_mean       posterior mode (ignoring constraints, may be outside the feasible range)
%  r_std        posterior std  (per parameter; ignoring constraints, >= actual posterior std)
%  r_geom_mean  posterior mode (ignoring constraints, may be outside the feasible range)
%  r_geom_std   posterior geom std  (per param.; ignoring constraints, >= actual posterior geom std)
%  r_samples    cell array of data struct with sampled parameter values
%
% With default options, the function uses the information from input files; 
% Set the option 'pb_options.use_python_version_defaults=1' for a direct comparison to the python parameter balancing tool
%
% This function calls the functions 'pb_task', 'parameter_balancing', and 'pb_output'

if exist('dependencies_check_once','file')
  dependencies_check_once('parameter_balancing_dependencies');
end

eval(default('pb_options', 'struct'));

pb_options = pb_update_options(join_struct(parameter_balancing_options, pb_options));

% ----------------------------------------------------------
% load model

if pb_options.verbose,
  if ischar(model_file),
    display(sprintf('o Using model file %s', model_file))
  else
    display('o Using model given as a data structure (SBtab document or network struct)')
  end
end

network = network_import_model(model_file, struct('load_quantity_table',0));

if pb_options.set_water_conc_to_one,
  if pb_options.verbose,
    display('o Setting water concentration to 1 and removing water from the stoichiometric matrix (setting its stoichiometric coefficients to 0');
  end
  if isempty(pb_options.ind_water),
    pb_options.ind_water = network_find_water(network);
  end
  pb_options.c_fix(pb_options.ind_water) = 1;
  network.N(pb_options.ind_water,:) = 0;
elseif length(network_find_water(network)),
  if pb_options.verbose,
    display('The network contains water as a species, you might want to remove it by setting the option "pb_options.set_water_conc_to_one=1"');
  end
end


if isfield(network,'metabolite_is_an_enzyme'),
  if sum(network.metabolite_is_an_enzyme),
    warning('At least one of the model species appears to be an enzyme. Parameter balancing currently cannot handle this case. Please remove all enzyme species from your model and run parameter balancing again.')
  end
end


% ----------------------------------------------------------
% load parameter_prior and define relevant quantities

parameter_prior = parameter_balancing_prior([],pb_options.parameter_prior_file, pb_options.verbose); 
parameter_prior = pb_parameter_prior_adjust(parameter_prior, pb_options); 

[model_quantities, basic_quantities, data_quantities, pseudo_quantities] = pb_quantities(parameter_prior, network, pb_options);

% ----------------------------------------------------------
% load kinetic data

if pb_options.verbose,
  if length(data_file), 
    if iscell(data_file),
      for it = 1:length(data_file),
        display(sprintf('o Using data file %s', input_description(data_file{it}))); 
      end
    else
      display(sprintf('o Using data file %s', input_description(data_file))); 
    end
  end
end

kinetic_data_options = struct('use_sbml_ids', pb_options.use_sbml_ids, 'use_kegg_ids', pb_options.use_kegg_ids, 'use_python_version_defaults', pb_options.use_python_version_defaults, 'verbose', pb_options.verbose, 'table_id', pb_options.data_table_id, 'enforce_ranges', pb_options.enforce_ranges);
% added 2026-11-22: how repeated data values are combined ('geometric' by default; 'arithmetic' to reproduce older results)
if isfield(pb_options, 'repeated_values_mean') && ~isempty(pb_options.repeated_values_mean)
  kinetic_data_options.repeated_values_mean = pb_options.repeated_values_mean;
end
kinetic_data = kinetic_data_load(data_quantities, parameter_prior, network, data_file, kinetic_data_options);

kinetic_data_orig = kinetic_data;
kinetic_data      = pb_kinetic_data_adjust(kinetic_data, parameter_prior, network, pb_options);

% Display the adjusted data
% pb_kinetic_data_show(kinetic_data);

% -----------------------------------------------------------
% Run parameter balancing

task = pb_task(network, kinetic_data, parameter_prior, model_quantities, basic_quantities, pseudo_quantities,[],pb_options);

result = pb_calculation(task, parameter_prior, pb_options);

[r, r_mean, r_std, r_geom_mean, r_geom_std, r_orig, r_samples, ~, ~, r_min, r_max] = pb_output(result, kinetic_data_orig, pb_options, network);

if pb_options.fix_irreversible_reactions,
  %% irreversible reactions are reactions whose log10 Keq value, divided by 
  %% the sum of substrate and product molecularities, is below -5 or above 5.
  %% for our test, we consider the data Keq values (if a value is nan, we replace it by the balanced Keq for the same reaction)
  molecularity_sums  = sum(abs(network.N),1)';
  log10_Keq          = log10(r_orig.Keq);
  ind_missing        = ~isfinite(log10_Keq);
  log10_Keq(ind_missing) = log10(r.Keq(ind_missing));
  ind_irreversible   = find(abs(log10_Keq) ./ molecularity_sums > 5);
  if length(ind_irreversible),
    sign_irreversible  = sign(log10_Keq(ind_irreversible));
    if pb_options.verbose,
      display('parameter_balancing_sbtab: setting backward Kcat values of supposedly irreversible reactions (and forward Kcat values of supposedly irreversible reactions in reverse direction) to 0');
    end
    r.Kcatr(sign_irreversible==1)  = 0;
    r.Kcatf(sign_irreversible==-1) = 0;
  end
end

network.kinetics = r;


% ----------------------------------------------------------

function description = input_description(data_file)

if ischar(data_file),
  description = data_file;
else
  description = '[SBtab object]';
end
