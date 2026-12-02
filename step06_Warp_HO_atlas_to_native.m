% step06_Warp_HO_atlas_to_native.m
% =================================================================
% Inverse-warp the combined Harvard-Oxford atlas from MNI into each subject's
% native (T1) space using the y_ deformation field of the T1 segmentation,
% nearest neighbor so labels stay intact. One small 3D image per subject.
%
% Run step04_Regional_tSNR_HarvardOxford.py first: it writes the MNI atlas this reads
% (PipelineQC/pBOLD/atlas/HO_combined_2mm_MNI.nii).
%
% Saves, per subject:
%   <brainRoot>/<subj>/T1/wHO_combined_2mm_MNI.nii
% =================================================================

spm('defaults', 'fmri');
spm_jobman('initcfg');

brainRoot    = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain';
pipelineRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC';
hoMNI        = fullfile(pipelineRoot, 'pBOLD', 'atlas', 'HO_combined_2mm_MNI.nii');
exclude      = {'PB_015_02', 'PB_024_02'};

if ~exist(hoMNI, 'file')
    error('MNI atlas not found: %s\nRun step04_Regional_tSNR_HarvardOxford.py first.', hoMNI);
end

d = dir(fullfile(brainRoot, 'PB_*_0*'));
subjects = {d([d.isdir]).name};
subjects = setdiff(subjects, exclude);
fprintf('Found %d subjects.\n', numel(subjects));

missing = {};
for s = 1:numel(subjects)
    subj  = subjects{s};
    t1Dir = fullfile(brainRoot, subj, 'T1');

    % REDO Nov 2026: some sessions hold two T1 images. The classic preprocessing
    % used one of them, and only that one has a y_ file. The T1 taken here is the
    % one the y_ file belongs to (same name without the 'y_').
    yy = dir(fullfile(t1Dir, 'y_t1_*.nii'));          % forward field, T1 segment
    if isempty(yy)
        fprintf('%s: y_ file missing\n', subj);
        missing{end+1} = subj; %#ok<SAGROW>
        continue;
    end
    yField = fullfile(t1Dir, yy(1).name);
    t1Img  = fullfile(t1Dir, yy(1).name(3:end));       % 'y_t1_xxx.nii' -> 't1_xxx.nii'
    if ~exist(t1Img, 'file')
        fprintf('%s: T1 %s missing\n', subj, t1Img);
        missing{end+1} = subj; %#ok<SAGROW>
        continue;
    end

    outFile = fullfile(t1Dir, 'wHO_combined_2mm_MNI.nii');
    if exist(outFile, 'file')
        fprintf('%s: already warped\n', subj);
        continue;
    end

    clear matlabbatch
    matlabbatch{1}.spm.util.defs.comp{1}.inv.comp{1}.def = {yField};
    matlabbatch{1}.spm.util.defs.comp{1}.inv.space       = {t1Img};
    matlabbatch{1}.spm.util.defs.out{1}.pull.fnames      = {hoMNI};
    matlabbatch{1}.spm.util.defs.out{1}.pull.savedir.saveusr = {t1Dir};
    matlabbatch{1}.spm.util.defs.out{1}.pull.interp = 0;     % nearest, labels
    matlabbatch{1}.spm.util.defs.out{1}.pull.mask   = 0;
    matlabbatch{1}.spm.util.defs.out{1}.pull.fwhm   = [0 0 0];

    fprintf('%s: warping HO to native...\n', subj);
    spm_jobman('run', matlabbatch);
    % writes wHO_combined_2mm_MNI.nii into t1Dir
end

if ~isempty(missing)
    fprintf('\nSkipped (no y_ or T1):\n');
    fprintf('  %s\n', missing{:});
end
fprintf('Done.\n');
