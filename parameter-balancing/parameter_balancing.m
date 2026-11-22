function [balanced_parameters_SBtab, pb_options, network, r_mode, r_orig, kinetic_data, r_samples, parameter_prior, r_mean, r_std, r_geom_mean, r_geom_std, task, result, matrices, r_min, r_max] = parameter_balancing(model_file, output_file, data_file, prior_file, pb_options_file, model_name, pb_options_in)

% PARAMETER_BALANCING Read model from SBML file; read data and general options from SBtab files; write results to output files
%
% balanced_parameters_SBtab = parameter_balancing(model_file, output_file, data_file, prior_file, pb_options_file, model_name, pb_options)
%
% Output:
%  balanced_parameters_SBtab: (struct) SBtab data structure containing the balanced model parameters
%  pb_options (struct) Options used for parameter balancing
% 
% Additional options can be provided as a matlab struct "pb_options". 
% (for a list of possible options, see "parameter_balancing_options")
%
% Arguments:
%
% model_file:     Model in SBML or SBtab format (path and filename), or SBtab document object
%                 (with tables Reaction and Compound), or network struct
% output_file:    File basename (including directory path) for output files (empty: no output files)
% data_file:      (optional) Data in SBtab format (path and filename), or SBtab table or document object
% prior_file:     (optional) Prior table in SBtab format (path and filename), or SBtab table or document object
% pb_options_file:(optional) Options table in SBtab format (path and filename), or SBtab table or document object
%                 (Config table, e.g. TableID 'ConfigurePB')
% model_name:     (optional) Model name 
% pb_options_in:  (optional) Matlab struct with options, overriding options given in [pb_options_file]
% 
% For a usage example, see demo_pb.m
%
% Output files (if output_file is given; output_file is used as a basename):
%   <output_file>_balanced_parameters.tsv  SBtab document: table 'Parameter' (balanced parameters), table
%                   'PriorTable' (copy of the prior table used) and table 'OptionsPB' (options). The table
%                   'Parameter' states the prior table in its attributes PriorTable (file name), PriorTableVersion
%                   (attribute Version of the prior table) and PriorTableChecksum ('sha256:...', SHA-256 checksum of
%                   the bytes of the prior file, computed automatically; see mnt_prior_provenance)
%   <output_file>_preprocessed_data.tsv    data used (after preprocessing)
%   <output_file>_options.tsv              options
%   <output_file>_samples.tsv              sampled parameter sets (if pb_options.n_samples > 0)
%
% Optional arguments can be left empty ('[]')

  
% ----------------------------------------------------------------------
% Options
  
if exist('dependencies_check_once','file')
  dependencies_check_once('parameter_balancing_dependencies');
end

eval(default('output_file', '[]', 'data_file', '[]', 'prior_file', '[]', 'pb_options_file', '[]', 'model_name', '[]', 'pb_options_in','struct'));

pb_options                     = parameter_balancing_options;
pb_options.flag_check          = 0;
pb_options.flag_minimal_output = 0;

if ~isempty(pb_options_file),
  pb_options_table = sbtab_table_from_input(pb_options_file, {'ConfigurePB','OptionsPB'}, 'Config');
  % option names in column !ID (in older files: !Option)
  option_column = 'ID';
  if ~sbtab_table_has_column(pb_options_table,'ID'), option_column = 'Option'; end
  pb_options = join_struct(pb_options,sbtab_table_to_simple_struct(pb_options_table,option_column,'Value'));
end
pb_options = join_struct(pb_options, pb_options_in);
pb_options.parameter_prior_file = prior_file;
pb_options.parametrisation      = 'all';

if ~pb_options.use_data, data_file = []; end

global log_text
log_text = '';


% ----------------------------------------------------------------------
% Banner

if pb_options.verbose,
  display(sprintf('------------------------------------------------'));
  display(sprintf('Parameter balancing for kinetic metabolic models'));
  display(sprintf('------------------------------------------------\n'));
  display(sprintf('Running parameter balancing\n'))
end


% ----------------------------------------------------------------------
% Parameter balancing; builds model struct 'network' with balanced kinetic parameters (in field 'kinetics')

tic

[network, r_mode, r_orig, kinetic_data, r_samples, parameter_prior, r_mean, r_std, r_geom_mean, r_geom_std, task, result, r_min, r_max] = parameter_balancing_sbtab(model_file, data_file, pb_options);

elapsed_time = toc;

if length(log_text),
  if pb_options.verbose,
    display(sprintf(log_text))
  end
end


% ----------------------------------------------------------------------
% Checks and diagnostic graphics

if pb_options.flag_check,

  show_concentrations = pb_options.include_metabolic;
  show_dmu0 = 0;
  pb_check(network.kinetics, r_orig, network, parameter_prior, 1, show_concentrations, show_dmu0)

  %% --------------------
  %% check for violated haldane relationships

  modular_rate_law_haldane_kcat(network);

  %% modular_rate_law_haldane(network,[],3);
  %% 
  %% ind_violated_haldane = find(abs(log10(r_orig.Keq))>30); 
  %% if length(ind_violated_haldane), 
  %%   display('Violated Haldane relationships in original data:');
  %%   network.actions(ind_violated_haldane)
  %% end
  
end


% ----------------------------------------------------------------------
% Convert results (kinetics data structure) to SBtab table struct and save to file

opt_output = struct('write_all_quantities', pb_options.write_all_quantities, 'use_sbml_ids',0,'document_name',model_name,'kinetics_mode',r_mode,'standard_concentration',pb_options.standard_concentration);

if pb_options.flag_minimal_output,
  opt_output.more_column_names   = {'UnconstrainedGeometricMean', 'UnconstrainedGeometricStd', 'UnconstrainedMean', 'UnconstrainedStd'};
  opt_output.more_column_data    = {r_geom_mean,r_geom_std,r_mean,r_std};
end

opt_output.flag_minimal_output = pb_options.flag_minimal_output;

balanced_parameters_SBtab = modular_rate_law_to_sbtab(network,[],opt_output);

% output_file is used as a basename for all output files; remove a ".tsv" extension if given
if length(output_file) > 4 && strcmp(output_file(end-3:end), '.tsv'),
  output_file = output_file(1:end-4);
end

if length(output_file),
  %% save table with preprocessed data
  kinetic_data_save(kinetic_data, network, [output_file '_preprocessed_data.tsv'], [], pb_options.verbose, pb_options.standard_concentration);

  %% save balanced parameters as an SBtab document (changed 2026-11-22): table 'Parameter' (balanced
  %% parameters, first table, so readers that take the first table still work), the prior table used
  %% ('PriorTable'), and the options ('OptionsPB'). The table 'Parameter' states the prior table in its
  %% attributes PriorTable, PriorTableVersion, PriorTableChecksum (see mnt_prior_provenance)
  [prior_table, provenance] = mnt_prior_provenance(prior_file);
  for fn = fieldnames(provenance)'
    if ~isempty(provenance.(fn{1})), balanced_parameters_SBtab = sbtab_table_add_attribute(balanced_parameters_SBtab, fn{1}, provenance.(fn{1})); end
  end
  options_table = options_to_sbtab(pb_options,struct('TableName','Options for parameter balancing','TableID','OptionsPB','Method','parameter-balancing','verbose',0));
  result_document = sbtab_document_construct(struct('Document','Parameter balancing result'), ...
                                             {'Parameter','PriorTable','OptionsPB'}, {balanced_parameters_SBtab, prior_table, options_table});
  sbtab_document_save_to_one(result_document, [output_file '_balanced_parameters.tsv'], 0);
  if pb_options.verbose,
    display(sprintf('\nWriting output SBtab file %s', output_file))
  end
end


% ----------------------------------------------------------------------
% Convert posterior samples (kinetics data structure) to SBtab table struct and save to file

if pb_options.n_samples > 0,
  for itt = 1:pb_options.n_samples, 
    opt_output.more_column_names{itt} = ['Sample', num2str(itt)]; 
  end
  opt_output.more_column_data  = r_samples;
  sampled_parameter_sets_SBtab = modular_rate_law_to_sbtab(network,[],opt_output);
  
  if length(output_file),
    output_file_samples = [output_file '_samples.tsv'];
    sbtab_table_save(sampled_parameter_sets_SBtab,struct('filename', output_file_samples,'verbose',0));
    if pb_options.verbose,
      display(sprintf('\nWriting sampled parameter sets to output file %s', output_file_samples))
    end
  end
end


% ----------------------------------------------------------------------
% Save options to SBtab file

if length(output_file),
  output_file_pb_options = [output_file '_options.tsv'];
  sbtab_table_save(options_to_sbtab(pb_options,struct('filename', output_file_pb_options,'TableName','Options for parameter balancing','TableID','OptionsPB','Method','parameter-balancing','verbose',0)));
  if pb_options.verbose,
    display(sprintf('Writing options to SBtab file %s', output_file_pb_options))
  end
end


% ----------------------------------------------------------------------
% Save result matrices (describing constraints and posterior) to file

if pb_options.export_posterior_matrices && isempty(output_file),
  warning('Option "export_posterior_matrices" is ignored because no output file name is given');
end

if pb_options.export_posterior_matrices && length(output_file), 
  output_dir_matrices = [output_file '_posterior_matrices'];
  
  ind_variable_names   = task.q.names;
  all_variable_names   = task.xmodel.names;
  constraint_names     = numbered_names('constraint',length(result.constraints_on_q_bineq),0);
  precision = 15; % digits
  matrices_txt.DependenceMatrix                  = pm(task.Q_xmodel_q,all_variable_names,ind_variable_names,1,precision);
  matrices_txt.MeanVector                        = pm(result.q_posterior.mean,ind_variable_names,{'Value'},1,precision);
  matrices_txt.CovarianceMatrix                  = pm(result.q_posterior.cov,ind_variable_names,ind_variable_names,1,precision);
  matrices_txt.InequalityConstraintMatrix        = pm(result.constraints_on_q_Aineq,constraint_names,ind_variable_names,1,precision);
  matrices_txt.InequalityConstraintRighthandSide = pm(result.constraints_on_q_bineq,constraint_names,{'Value'},1,precision);

  delimiter = ',';
  save_matlab_structure_to_tsv(matrices_txt, output_dir_matrices, delimiter);

  matrices.MeanVector                        = result.q_posterior.mean;
  matrices.CovarianceMatrix                  = result.q_posterior.cov;
  matrices.InequalityConstraintMatrix        = result.constraints_on_q_Aineq;
  matrices.InequalityConstraintRighthandSide = result.constraints_on_q_bineq;
  matrices.ExtensionMatrix                   = task.Q_xmodel_q;

else
  matrices = [];
end

if pb_options.verbose,
  display(sprintf('Calculation time: %f seconds\n',elapsed_time));
end

% ----------------------------------------------------------------------
% Write log file

if pb_options.write_log_file && isempty(output_file),
  warning('Option "write_log_file" is ignored because no output file name is given');
end

if pb_options.write_log_file && length(output_file),
  log_file = [output_file '_log.txt'];
  if pb_options.verbose,
    display(sprintf('Writing log file %s',log_file));
  end
  fid = fopen(log_file,'w');

  fprintf(fid,'------------------------------------------------\n');
  fprintf(fid,'Parameter balancing for kinetic metabolic models\n');
  fprintf(fid,'------------------------------------------------\n');
  fprintf(fid,log_text);
  fprintf(fid,'\nNumber of metabolic reactions: %d\n',size(network.N,2));
  fprintf(fid,'Number of model parameters:    %d\n',length(result.xmodel_posterior.mode));
  fprintf(fid,'Calculation time:              %f seconds\n',elapsed_time);
  fclose(fid);
end

log_text = '';
