% step02_SecondLevel_FaceMotor_3pipelines.m
% Run this file directly (Run button or F5), after
% step01_FirstLevel_FaceMotor_3pipelines.m has finished.
%
% Second level (one-sample t-test per contrast) of the Face / Button press
% model, for the three pipelines. It joins SecondLevel_ModelFaceSanity.m,
% SecondLevel_ModelFaceSanityOptcom.m and SecondLevel_ModelFaceSanityTed.m,
% with their settings.
%
% Pipeline   first-level folder               second-level folder
% Classic    ResultsPBFA_ModelSanity          SecondLevel/FaceModelSanity
% Optcom     ResultsPBFA_ModelSanityOptcom    SecondLevel/FaceModelSanityOptcom
% Ted        ResultsPBFA_ModelSanityTed       SecondLevel/FaceModelSanityTed
% Inside each: one subfolder per contrast, named as in ModelSanityFA_ConMat.csv.
%
% OLD RESULTS ARE NOT DELETED. If a second-level folder from before the redo
% is there, it is renamed by adding "_beforeRedo" (FaceModelSanity ->
% FaceModelSanity_beforeRedo), and the new results take the usual name, so
% the comparison scripts in PipelineQC find them without a path change.

clear; clc;

%% ======================= SETTINGS =======================

brainDir   = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain';
secondRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/SecondLevel';
conMatFile = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain/ImagingAnalysis/ModelSanityFA_ConMat.csv';

pipelines = { ...
    'Classic', 'ResultsPBFA_ModelSanity',       'FaceModelSanity'; ...
    'Optcom',  'ResultsPBFA_ModelSanityOptcom', 'FaceModelSanityOptcom'; ...
    'Ted',     'ResultsPBFA_ModelSanityTed',    'FaceModelSanityTed'};

% Not in the second level: PB_015_02 and PB_024_02 have no face session,
% PB_021 does not exist, PB_001_02 is excluded for head motion.
EXCLUDE = {'PB_001_02', 'PB_015_02', 'PB_021_02', 'PB_024_02'};

nCon = 2;                         % con_0001 (Face) and con_0002 (Button press)
redoMarker = 'REDO_Nov2026.txt';  % written in each new folder so the script knows it is new

%% ======================= SESSIONS =======================

conMat = readtable(conMatFile);

d = dir(fullfile(brainDir, 'PB_*_02'));
d = d([d.isdir]);
sessions = setdiff({d.name}, EXCLUDE);

% The same sessions go into the three pipelines: a session is used when its
% con images exist for all three. The others are printed with what is missing.
use = true(size(sessions));
for s = 1:numel(sessions)
    for p = 1:size(pipelines, 1)
        for i = 1:nCon
            f = fullfile(brainDir, sessions{s}, pipelines{p,2}, sprintf('con_%04d.nii', i));
            if ~isfile(f)
                if use(s), fprintf('LEFT OUT %s: no %s\n', sessions{s}, f); end
                use(s) = false;
            end
        end
    end
end
sessions = sessions(use);
fprintf('\n%d sessions in each second level:\n', numel(sessions));
fprintf('  %s\n', sessions{:});
if isempty(sessions)
    error('No session has con images for all three pipelines.');
end

%% ======================= SPM =======================

spm('Defaults', 'fMRI');
spm_jobman('initcfg');

for p = 1:size(pipelines, 1)
    analysisPath = fullfile(secondRoot, pipelines{p,3});

    % a folder from before the redo is renamed, not deleted
    if isfolder(analysisPath) && ~isfile(fullfile(analysisPath, redoMarker))
        oldName = [analysisPath '_beforeRedo'];
        if isfolder(oldName)
            error('%s exists already. Rename or move it, then run again.', oldName);
        end
        movefile(analysisPath, oldName);
        fprintf('Old results moved to %s\n', oldName);
    end
    if ~isfolder(analysisPath), mkdir(analysisPath); end
    fclose(fopen(fullfile(analysisPath, redoMarker), 'w'));

    fid = fopen(fullfile(analysisPath, 'subjects.txt'), 'w');
    fprintf(fid, '%s\n', sessions{:});
    fclose(fid);

    matlabbatch = {};
    for i = 1:nCon
        k = (i*3) - 2;  l = (i*3) - 1;  m = i*3;

        conDir = fullfile(analysisPath, conMat.Contrast{i});
        if ~isfolder(conDir), mkdir(conDir); end
        % a second run of this script replaces its own earlier result
        if isfile(fullfile(conDir, 'SPM.mat')), delete(fullfile(conDir, 'SPM.mat')); end

        scans = cell(numel(sessions), 1);
        for s = 1:numel(sessions)
            scans{s} = fullfile(brainDir, sessions{s}, pipelines{p,2}, sprintf('con_%04d.nii,1', i));
        end

        matlabbatch{k}.spm.stats.factorial_design.dir = {conDir};
        matlabbatch{k}.spm.stats.factorial_design.des.t1.scans = scans;
        matlabbatch{k}.spm.stats.factorial_design.cov = struct('c', {}, 'cname', {}, 'iCFI', {}, 'iCC', {});
        matlabbatch{k}.spm.stats.factorial_design.multi_cov = struct('files', {}, 'iCFI', {}, 'iCC', {});
        matlabbatch{k}.spm.stats.factorial_design.masking.tm.tm_none = 1;
        matlabbatch{k}.spm.stats.factorial_design.masking.im = 1;
        matlabbatch{k}.spm.stats.factorial_design.masking.em = {''};
        matlabbatch{k}.spm.stats.factorial_design.globalc.g_omit = 1;
        matlabbatch{k}.spm.stats.factorial_design.globalm.gmsca.gmsca_no = 1;
        matlabbatch{k}.spm.stats.factorial_design.globalm.glonorm = 1;
        matlabbatch{l}.spm.stats.fmri_est.spmmat(1) = cfg_dep('Factorial design specification: SPM.mat File', substruct('.','val', '{}',{k}, '.','val', '{}',{1}, '.','val', '{}',{1}), substruct('.','spmmat'));
        matlabbatch{l}.spm.stats.fmri_est.write_residuals = 0;
        matlabbatch{l}.spm.stats.fmri_est.method.Classical = 1;
        matlabbatch{m}.spm.stats.con.spmmat(1) = cfg_dep('Model estimation: SPM.mat File', substruct('.','val', '{}',{l}, '.','val', '{}',{1}, '.','val', '{}',{1}), substruct('.','spmmat'));
        matlabbatch{m}.spm.stats.con.consess{1}.tcon.name = conMat.Contrast{i};
        matlabbatch{m}.spm.stats.con.consess{1}.tcon.weights = 1;
        matlabbatch{m}.spm.stats.con.consess{1}.tcon.sessrep = 'none';
        matlabbatch{m}.spm.stats.con.delete = 0;
    end
    save(fullfile(analysisPath, 'matlabbatch.mat'), 'matlabbatch');
    spm_jobman('run', matlabbatch);
    fprintf('DONE second level %s: %s (n = %d)\n', pipelines{p,1}, analysisPath, numel(sessions));
end
