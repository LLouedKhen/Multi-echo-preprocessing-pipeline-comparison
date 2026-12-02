% step01_FirstLevel_FaceMotor_3pipelines.m
% Run this file directly (Run button or F5). No wrapper, no input argument.
%
% First level of the Face / Button press model (ModelSanityFA_ConMat.csv) on
% the reprocessed FA sessions (PB_xxx_02), for the three pipelines. It joins
%   FIrstLevelPB_FA_Sanity.m, FirstLevelPB_FA_SanityOptcom.m, FIrstLevelPB_FA_SanityTed.m
% The model is unchanged: per run 3 conditions (Stim Onset C P, response1Onsets,
% response2Onsets), 24 nuisance columns, hpf 128, FAST, mask_ICV, 2 contrasts.
%
% Pipeline   images                                           results folder (in the session)
% Classic    RunN/s8STCPBFA*.nii                              ResultsPBFA_ModelSanity
% Optcom     RunN/tedana/TEDs8TEDwuTED_desc-optcom_bold.nii   ResultsPBFA_ModelSanityOptcom
% Ted        RunN/tedana/TEDs8TEDwuTED_desc-denoised_bold.nii ResultsPBFA_ModelSanityTed
%
% Nuisance file per run = [18 physio columns, 6 motion columns]:
%   Classic        RunN/rpmultiple_regressors.txt (the file of the classic
%                  first levels; built here if it is not there)
%   Optcom and Ted RunN/tedana/nuisance_physio_motion_24.txt, built here from
%                  the same 18 physio columns + the echo-1 motion file
%                  rp_TEDa*_e1_*.txt written by PB_preprocess_optcom_tedana
%
% A session/pipeline that is already done (resDone...txt in the session
% folder) is not run again. A session whose images are not there yet is
% listed at the end with the reason, and is picked up the next time the
% script is run.

clear; clc;

%% ======================= SETTINGS =======================

S.dataPathI  = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain';
S.dataPathB  = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/FA';
S.conMatFile = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain/ImagingAnalysis/ModelSanityFA_ConMat.csv';
S.maskFile   = '/Users/sysadmin/Documents/MATLAB/spm12/tpm/mask_ICV.nii';

% name, results folder, done-flag file (same names as in the three original scripts)
S.pipelines = { ...
    'Classic', 'ResultsPBFA_ModelSanity',       'resDonePBFAModelSanity.txt'; ...
    'Optcom',  'ResultsPBFA_ModelSanityOptcom', 'resDonePBFAModelSanityOptcom.txt'; ...
    'Ted',     'ResultsPBFA_ModelSanityTed',    'resDonePBFAModelSanityTed.txt'};

% Sessions run at the same time. 3 = same as the preprocessing (16 GB of
% memory). Set it to 0 if PB_preprocess_optcom_tedana is still running in
% another MATLAB window: 0 means one session at a time, no parallel pool.
nWorkers = 3;

% Acquisition and model settings
S.TR        = 2.1;   % seconds
S.fmri_t    = 46;    % number of slices
S.fmri_t0   = 23;    % middle slice = middle of the TR, as in the slice timing (reference 1050 ms)
S.hpf       = 128;
S.nTrialsRun1 = 51;  % FA: 102 trials, rows 1:51 = Run1, 52:end = Run2

%% ======================= RUN =======================

conmat    = readtable(S.conMatFile);
S.conNames = conmat.Contrast;
S.conW     = table2array(conmat(:, 2:end));

d = dir(fullfile(S.dataPathI, 'PB_*_02'));
d = d([d.isdir]);
sessions = {d.name};
fprintf('%d FA sessions in %s\n', numel(sessions), S.dataPathI);

spm('Defaults', 'fMRI');
spm_jobman('initcfg');
spmDir = spm('Dir');

if nWorkers > 0 && isempty(gcp('nocreate'))
    parpool(nWorkers);
end

out = cell(1, numel(sessions));
parfor (k = 1:numel(sessions), nWorkers)
    out{k} = run_session(sessions{k}, S, spmDir);
end

%% ======================= SUMMARY =======================

fprintf('\n================ SUMMARY ================\n');
for p = 1:size(S.pipelines, 1)
    nDone = 0;
    for k = 1:numel(sessions)
        if exist(fullfile(S.dataPathI, sessions{k}, S.pipelines{p,3}), 'file'), nDone = nDone + 1; end
    end
    fprintf('%-8s first levels done: %d of %d sessions\n', S.pipelines{p,1}, nDone, numel(sessions));
end
allMsg = [out{:}];
if isempty(allMsg)
    fprintf('Nothing skipped, no errors.\n');
else
    fprintf('\nNot run (reason):\n');
    for q = 1:numel(allMsg)
        fprintf('  %s\n', allMsg{q});
    end
end


%% =========================================================================
%% LOCAL FUNCTIONS
%% =========================================================================

function msgs = run_session(sess, S, spmDir)
% All pipelines of one FA session. Returns a cell of texts for what was not run.
msgs = {};
addpath(fullfile(spmDir, 'config'));
addpath(fullfile(spmDir, 'matlabbatch'));
addpath(spmDir);
spm('Defaults', 'fMRI');
spm_get_defaults('cmdline', true);
spm_jobman('initcfg');

sessDir = fullfile(S.dataPathI, sess);

% anything left to do for this session?
todo = false;
for p = 1:size(S.pipelines, 1)
    if ~exist(fullfile(sessDir, S.pipelines{p,3}), 'file'), todo = true; end
end
if ~todo, return; end

% ---------- behavioral folder: same participant number (PB_007_02 <-> PBF...007) ----------
num = sscanf(sess, 'PB_%d_02');
dB  = dir(fullfile(S.dataPathB, 'PBF*'));
dB  = dB([dB.isdir]);
thisPathB = '';
for q = 1:numel(dB)
    if str2double(regexp(dB(q).name, '\d+', 'match', 'once')) == num
        thisPathB = fullfile(S.dataPathB, dB(q).name);
    end
end
if isempty(thisPathB)
    msgs{end+1} = sprintf('%s: no PBF folder with participant number %d in %s', sess, num, S.dataPathB);
    return
end

try
    % ---------- onsets ----------
    intake   = dir(fullfile(thisPathB, '*_IntakeData.csv'));
    triggers = readtable(fullfile(thisPathB, intake(1).name));
    trig1 = triggers.Trigger1;
    trig2 = triggers.Trigger2;

    regs    = dir(fullfile(thisPathB, 'Face_*Block1.csv'));
    allRegs = readtable(fullfile(thisPathB, regs(1).name));

    regs1 = force_numeric(allRegs(1:S.nTrialsRun1, :));
    regs2 = force_numeric(allRegs(S.nTrialsRun1+1:end, :));

    regs1CP = regs1(regs1.Condition == 1 & regs1.StimPresent == 1, :);
    regs2CP = regs2(regs2.Condition == 1 & regs2.StimPresent == 1, :);

    onsets = cell(2, 3);
    onsets{1,1} = regs1CP.StimOnset - trig1;
    onsets{1,2} = regs1.Resp1Onset  - trig1;
    onsets{1,3} = regs1.Resp2Onset  - trig1;
    onsets{2,1} = regs2CP.StimOnset - trig2;
    onsets{2,2} = regs2.Resp1Onset  - trig2;
    onsets{2,3} = regs2.Resp2Onset  - trig2;
catch ME
    msgs{end+1} = sprintf('%s: behavioral files in %s: %s', sess, thisPathB, ME.message);
    return
end
condNames = {'Stim Onset C P', 'response1Onsets', 'response2Onsets'};

% ---------- the three pipelines ----------
for p = 1:size(S.pipelines, 1)
    pipe    = S.pipelines{p,1};
    resDir  = fullfile(sessDir, S.pipelines{p,2});
    flag    = fullfile(sessDir, S.pipelines{p,3});
    if exist(flag, 'file'), continue; end

    try
        % images and nuisance file of each run
        scans = cell(1, 2); nuis = cell(1, 2); why = '';
        for r = 1:2
            runDir = fullfile(sessDir, sprintf('Run%d', r));
            tedDir = fullfile(runDir, 'tedana');
            switch pipe
                case 'Classic'
                    scans{r} = cellstr(spm_select('FPList', runDir, '^s8STCPBFA.*\.nii$'));
                case 'Optcom'
                    scans{r} = cellstr(spm_select('ExtFPList', tedDir, '^TEDs8TEDwuTED_desc-optcom_bold\.nii$', Inf));
                case 'Ted'
                    scans{r} = cellstr(spm_select('ExtFPList', tedDir, '^TEDs8TEDwuTED_desc-denoised_bold\.nii$', Inf));
            end
            if isempty(scans{r}) || isempty(scans{r}{1})
                why = sprintf('Run%d: smoothed images not found', r); break
            end
            [nuis{r}, why] = nuisance_file(runDir, pipe, numel(scans{r}));
            if ~isempty(why), why = sprintf('Run%d: %s', r, why); break; end
        end
        if ~isempty(why)
            msgs{end+1} = sprintf('%s %s: %s', sess, pipe, why); %#ok<AGROW>
            continue
        end

        if ~exist(resDir, 'dir'), mkdir(resDir); end
        % an SPM.mat without the done flag is from an interrupted run of this script
        if exist(fullfile(resDir, 'SPM.mat'), 'file'), delete(fullfile(resDir, 'SPM.mat')); end
        fprintf('First-Level analysis of %s, %s\n', sess, pipe);

        matlabbatch = {};
        matlabbatch{1}.spm.stats.fmri_spec.dir = {resDir};
        matlabbatch{1}.spm.stats.fmri_spec.timing.units   = 'secs';
        matlabbatch{1}.spm.stats.fmri_spec.timing.RT      = S.TR;
        matlabbatch{1}.spm.stats.fmri_spec.timing.fmri_t  = S.fmri_t;
        matlabbatch{1}.spm.stats.fmri_spec.timing.fmri_t0 = S.fmri_t0;
        for r = 1:2
            matlabbatch{1}.spm.stats.fmri_spec.sess(r).scans = scans{r};
            for c = 1:3
                matlabbatch{1}.spm.stats.fmri_spec.sess(r).cond(c).name     = condNames{c};
                matlabbatch{1}.spm.stats.fmri_spec.sess(r).cond(c).onset    = onsets{r,c};
                matlabbatch{1}.spm.stats.fmri_spec.sess(r).cond(c).duration = 0;
                matlabbatch{1}.spm.stats.fmri_spec.sess(r).cond(c).tmod     = 0;
                matlabbatch{1}.spm.stats.fmri_spec.sess(r).cond(c).pmod     = struct('name', {}, 'param', {}, 'poly', {});
                matlabbatch{1}.spm.stats.fmri_spec.sess(r).cond(c).orth     = 1;
            end
            matlabbatch{1}.spm.stats.fmri_spec.sess(r).multi     = {''};
            matlabbatch{1}.spm.stats.fmri_spec.sess(r).regress   = struct('name', {}, 'val', {});
            matlabbatch{1}.spm.stats.fmri_spec.sess(r).multi_reg = nuis(r);
            matlabbatch{1}.spm.stats.fmri_spec.sess(r).hpf       = S.hpf;
        end
        matlabbatch{1}.spm.stats.fmri_spec.fact = struct('name', {}, 'levels', {});
        matlabbatch{1}.spm.stats.fmri_spec.bases.hrf.derivs = [0 0];
        matlabbatch{1}.spm.stats.fmri_spec.volt    = 1;
        matlabbatch{1}.spm.stats.fmri_spec.global  = 'None';
        matlabbatch{1}.spm.stats.fmri_spec.mthresh = 0.3;
        matlabbatch{1}.spm.stats.fmri_spec.mask    = {S.maskFile};
        matlabbatch{1}.spm.stats.fmri_spec.cvi     = 'FAST';

        matlabbatch{2}.spm.stats.fmri_est.spmmat = {fullfile(resDir, 'SPM.mat')};
        matlabbatch{2}.spm.stats.fmri_est.write_residuals  = 0;
        matlabbatch{2}.spm.stats.fmri_est.method.Classical = 1;

        save(fullfile(resDir, 'matlabbatch.mat'), 'matlabbatch');
        spm_jobman('run', matlabbatch);

        % design width check:
        % contrast = 54 = 2 runs x (3 conditions + 24 nuisance); design = 54 + 2 constants = 56
        L = load(fullfile(resDir, 'SPM.mat'));
        nDesign   = size(L.SPM.xX.X, 2);
        nExpected = size(S.conW, 2) + numel(L.SPM.Sess);
        if nDesign ~= nExpected
            error('DESIGN WIDTH MISMATCH: design has %d columns, contrast is %d + %d constants = %d', ...
                nDesign, size(S.conW, 2), numel(L.SPM.Sess), nExpected);
        end

        matlabbatch = {};
        matlabbatch{1}.spm.stats.con.spmmat = {fullfile(resDir, 'SPM.mat')};
        for c = 1:2
            matlabbatch{1}.spm.stats.con.consess{c}.tcon.name    = S.conNames{c};
            matlabbatch{1}.spm.stats.con.consess{c}.tcon.weights = S.conW(c, :);
            matlabbatch{1}.spm.stats.con.consess{c}.tcon.sessrep = 'none';
        end
        matlabbatch{1}.spm.stats.con.delete = 1;
        spm_jobman('run', matlabbatch);

        fclose(fopen(flag, 'w'));
        fprintf('DONE %s, %s\n', sess, pipe);
    catch ME
        msgs{end+1} = sprintf('%s %s: ERROR %s', sess, pipe, ME.message); %#ok<AGROW>
        fprintf(2, '%s\n', msgs{end});
    end
end
end


%% ------------------------------------------------------------------------
function [file, why] = nuisance_file(runDir, pipe, nScans)
% Returns the 24-column nuisance file of one run for one pipeline, building
% it when needed. why = '' when fine, otherwise the reason it could not be made.
file = ''; why = '';
classicFile = fullfile(runDir, 'rpmultiple_regressors.txt');

% ----- 18 physio columns
% first choice: columns 1 to 18 of the classic nuisance file (what the classic
% first levels used); second: the PB_physio_T7 output multiple_regressors_*.txt
P = [];
if isfile(classicFile)
    A = readmatrix(classicFile);
    if size(A, 2) == 24, P = A(:, 1:18); end
end
if isempty(P)
    dP = dir(fullfile(runDir, 'multiple_regressors_*.txt'));
    if ~isempty(dP)
        A = readmatrix(fullfile(runDir, dP(1).name));
        if size(A, 2) >= 18, P = A(:, 1:18); end
    end
end
if isempty(P)
    why = 'no physio regressors (no rpmultiple_regressors.txt with 24 columns and no multiple_regressors_*.txt)';
    return
end

% ----- 6 motion columns
if strcmp(pipe, 'Classic')
    dM = dir(fullfile(runDir, 'rp_*.txt'));
    dM = dM(~strncmp({dM.name}, 'rp_TED', 6));        % not the echo-1 file of the TED preprocessing
else
    dM = dir(fullfile(runDir, 'rp_TEDa*_e1_*.txt'));  % echo 1
end
if isempty(dM)
    why = 'no motion file (rp_*.txt)'; return
end
M = readmatrix(fullfile(runDir, dM(1).name));
M = M(:, 1:6);

% ----- one row per volume
if size(P, 1) ~= nScans || size(M, 1) ~= nScans
    why = sprintf('ROW MISMATCH: scans=%d, physio rows=%d, motion rows=%d', nScans, size(P, 1), size(M, 1));
    return
end

N = [P, M]; %#ok<NASGU>
if strcmp(pipe, 'Classic')
    file = classicFile;
    if ~(isfile(classicFile) && size(readmatrix(classicFile), 2) == 24)
        save(file, 'N', '-ascii', '-double');
    end
else
    file = fullfile(runDir, 'tedana', 'nuisance_physio_motion_24.txt');
    save(file, 'N', '-ascii', '-double');
end
end


%% ------------------------------------------------------------------------
function T = force_numeric(T)
% Text columns become numbers, 'Not asked' becomes NaN
vars = T.Properties.VariableNames;
for v = 1:numel(vars)
    x = T.(vars{v});
    if isstring(x)
        x(x == "Not asked") = "";
        T.(vars{v}) = str2double(x);
    elseif iscell(x)
        x(strcmp(x, 'Not asked')) = {''};
        T.(vars{v}) = str2double(string(x));
    end
end
end
