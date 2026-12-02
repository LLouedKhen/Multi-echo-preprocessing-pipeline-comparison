function PB_face_sanity_pipeline_comparison()
% PB_face_sanity_pipeline_comparison
%
% Purpose
% -------
% Compare the Face BOLD response across THREE arms, so the
% echo-combination step and the ICA-denoising step are disentangled:
%
%   1. SimpleSum / ClassicPreproc
%      First-level: ResultsPBFA_ModelSanity   Second-level: FaceModelSanity / 'Face'
%
%   2. Optcom / optimally combined, NOT denoised
%      First-level: ResultsPBFA_ModelSanityOptcom   Second-level: FaceModelSanityOptcom / 'Face'
%
%   3. Tedana / ME-ICA denoised
%      First-level: ResultsPBFA_ModelSanityTed   Second-level: FaceModelSanityTed / 'Face'
%
% Contrasts: combination = Optcom - SimpleSum, denoising = Tedana - Optcom,
% total = Tedana - SimpleSum.
%
% This script does NOT rerun first- or second-level GLMs.
% It consumes existing con_*.nii and spmT_*.nii outputs.
%
% It generates:
%   - thresholded second-level maps
%   - cluster tables
%   - threshold summary tables
%   - overlap / Dice comparison between pipelines
%   - face-network ROI extraction from first-level contrast images
%   - paired ROI statistics
%   - publication-style QC/validation figures
%
% Inference thresholds
% --------------------
% Whole brain:
%   voxel-level p_FWE < .05 (random field theory, SPM.xVol), no extent
%   threshold. Cluster-level and peak-level FWE p-values (spm_P) are added to
%   the cluster table for description only.
%
% Small-volume correction (ROI spheres):
%   height p < .001 uncorrected, then peak p_FWE within the sphere.
%
% Output
% ------
% /Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC/FaceSanity/Results
% /Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC/FaceSanity/Figures
%
% Run:
% ----
% In MATLAB:
%   PB_face_sanity_pipeline_comparison
%
% Requirements:
% -------------
% - SPM12 on MATLAB path
% - Existing first-level con_0001.nii files
% - Existing second-level SPM.mat and spmT_0001.nii files

%% ======================== USER SETTINGS ===============================
brainRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain';
secondRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/SecondLevel';

qcRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC';
resultsDir = fullfile(qcRoot, 'Results', 'FaceSanity');
figDir     = fullfile(qcRoot, 'Figures', 'FaceSanity');
if ~exist(resultsDir, 'dir'), mkdir(resultsDir); end
if ~exist(figDir, 'dir'), mkdir(figDir); end

spmPath = '/Users/sysadmin/Documents/MATLAB/spm12';  % set to '' if already on path
if ~isempty(spmPath) && exist(spmPath, 'dir')
    addpath(spmPath);
end
spm('defaults','fmri');
spm_jobman('initcfg');

% Subject-session folders
subjectGlob = 'PB_*_02';

% Same list as step10 (Face PSC), so the ROI sample matches the group maps:
% PB_015_02 and PB_024_02 have no face session, PB_021 does not exist,
% PB_001_02 is excluded for head motion. PB_009_02 is IN.
excludeSubjects = {'PB_015_02','PB_024_02','PB_021_02','PB_001_02'};

% Contrast indices. First level: con_0001 is the Face contrast.
% Second level: the Face group model is in its own subfolder ('Face'),
% and inside that model the map is spmT_0001.
firstLevelConIndex  = 1;   % con_0001.nii at first level (Face), same as step10
secondLevelConIndex = 1;   % spmT_0001.nii inside the Face model
contrastLabel = 'Face';

% Three pipeline arms and the pairwise contrasts that decompose the effect:
%   combination = Optcom - SimpleSum (echo combination only)
%   denoising   = Tedana - Optcom    (ICA denoising only)
%   total       = Tedana - SimpleSum (full pipeline)
pipes = struct('name',{},'firstFolder',{},'secondParent',{});
pipes(end+1) = struct('name','SimpleSum','firstFolder','ResultsPBFA_ModelSanity',      'secondParent','FaceModelSanity');
pipes(end+1) = struct('name','Optcom',   'firstFolder','ResultsPBFA_ModelSanityOptcom','secondParent','FaceModelSanityOptcom');
pipes(end+1) = struct('name','Tedana',   'firstFolder','ResultsPBFA_ModelSanityTed',   'secondParent','FaceModelSanityTed');

contrasts = struct('label',{},'hi',{},'lo',{});
contrasts(end+1) = struct('label','combination','hi','Optcom','lo','SimpleSum');
contrasts(end+1) = struct('label','denoising',  'hi','Tedana','lo','Optcom');
contrasts(end+1) = struct('label','total',      'hi','Tedana','lo','SimpleSum');

% The Face and 'Button press' group models are sibling subfolders inside
% the same parent (FaceModelSanity, ...Optcom, ...Ted).
contrastSubfolder  = 'Face';

% Thresholds
pUnc = 0.001;       % voxel-height p < .001 uncorrected
pFWE = 0.05;        % voxel-level FWE threshold if SPM.xVol supports it

% ---- Neurosynth reference map (association-test z, FDR q<.01) -----------
% Compare each arm's whole-brain suprathreshold map to an independent
% meta-analytic reference (Neurosynth). The reference is a gzipped z-map,
% already FDR-thresholded, so any positive value marks a term-associated
% voxel. It is resampled onto the spmT grid (trilinear) and binarized at
% z>0. Set neurosynthMap='' to skip.
pipelineQCRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC';
nsHit = dir(fullfile(pipelineQCRoot, 'face*association-test*.nii*'));   % the Neurosynth 'face' map, whatever its study count
if isempty(nsHit), neurosynthMap = ''; warning('No Neurosynth face map found in %s; that comparison is skipped.', pipelineQCRoot);
else, neurosynthMap = fullfile(nsHit(1).folder, nsHit(1).name); end
neurosynthTerm = 'face';        % tag used in output filenames
neurosynthPosThresh = 0;            % keep z > this (map is already FDR-thresholded)

% Face-network ROIs: the 8 spheres of step10 (Face PSC).
% Coordinates are approximate MNI centers used here for validation only.
% Radius 8 mm is reasonable for extracting subject-level contrast values.
roiRadiusMM = 8;
roi = struct('name', {}, 'xyz', {});
roi(end+1) = struct('name','L_FFA', 'xyz',[-42 -52 -20]);
roi(end+1) = struct('name','R_FFA', 'xyz',[40 -52 -22]);
roi(end+1) = struct('name','L_OFA', 'xyz',[-48 -82 -6]);
roi(end+1) = struct('name','R_OFA', 'xyz',[48 -82 -6]);
roi(end+1) = struct('name','L_pSTS', 'xyz',[-52 -52 6]);
roi(end+1) = struct('name','R_pSTS', 'xyz',[52 -52 6]);
roi(end+1) = struct('name','L_Amygdala', 'xyz',[-20 -8 -14]);
roi(end+1) = struct('name','R_Amygdala', 'xyz',[20 -6 -16]);

%% ======================== SECOND-LEVEL MAPS (all arms) =================

% ---- Check who is in each second-level model (added 1 Dec 2026) ----------
% SPM.xY.P lists the first-level images that went into the group model.
% The script stops here if PB_009_02 is missing or if the three models do
% not have the same number of people, so stale group maps cannot pass.
for p = 1:numel(pipes)
    sDir = find_second_level_dir(secondRoot, pipes(p).secondParent, contrastSubfolder);
    tmp = load(fullfile(sDir, 'SPM.mat'), 'SPM');
    P = cellstr(tmp.SPM.xY.P);
    has009 = any(contains(P, 'PB_009_02'));
    fprintf('%s second level: %d images, PB_009_02 in model: %d, built %s\n', ...
        pipes(p).name, numel(P), has009, tmp.SPM.SPMid);
    dd = dir(fullfile(sDir, 'SPM.mat')); fprintf('   SPM.mat last written: %s\n', dd(1).date);
    if ~has009
        error('%s: PB_009_02 is not in %s. Rebuild this second level first.', pipes(p).name, sDir);
    end
    if numel(P) ~= 33
        error('%s: %d images in the group model, expected 33.', pipes(p).name, numel(P));
    end
end

fprintf('\n=== Second-level whole-brain maps ===\n');
maps = containers.Map('KeyType','char','ValueType','any');
for p = 1:numel(pipes)
    sDir = find_second_level_dir(secondRoot, pipes(p).secondParent, contrastSubfolder);
    fprintf('%s second level: %s\n', pipes(p).name, sDir);
    maps(pipes(p).name) = analyze_second_level_map(sDir, secondLevelConIndex, pipes(p).name, ...
        pUnc, pFWE, resultsDir, figDir);
end

% Pairwise thresholded-map overlap for each contrast (combination/denoising/total)
overlap = compare_thresholded_maps_multi(maps, contrasts, resultsDir, figDir);

% Independent meta-analytic (Neurosynth) reference comparison, per arm.
% Not wrapped in try/catch: a failure here means the reference map is wrong
% or missing, which should stop the run rather than pass silently.
compare_maps_to_neurosynth(maps, pipes, neurosynthMap, neurosynthTerm, ...
    neurosynthPosThresh, resultsDir, figDir);

%% ======================== FIRST-LEVEL ROI EXTRACTION ===================
fprintf('\n=== First-level face-network ROI extraction ===\n');

subjectDirs = dir(fullfile(brainRoot, subjectGlob));
subjectDirs = subjectDirs([subjectDirs.isdir]);
subjectNames = {subjectDirs.name};
subjectNames = setdiff(subjectNames, excludeSubjects, 'stable');
subjectNames = sort(subjectNames);

roiTable = table();

for s = 1:numel(subjectNames)
    subj = subjectNames{s};
    subjDir = fullfile(brainRoot, subj);

    conV = struct(); conY = struct(); haveAll = true;
    for p = 1:numel(pipes)
        cf = fullfile(subjDir, pipes(p).firstFolder, sprintf('con_%04d.nii', firstLevelConIndex));
        if ~isfile(cf)
            fprintf('Skipping %s: missing %s con file.\n', subj, pipes(p).name);
            haveAll = false; break;
        end
        conV.(pipes(p).name) = spm_vol(cf);
        conY.(pipes(p).name) = spm_read_vols(conV.(pipes(p).name));
    end
    if ~haveAll, continue; end

    for r = 1:numel(roi)
        b = struct();
        for p = 1:numel(pipes)
            nm = pipes(p).name;
            vals = extract_sphere_values(conY.(nm), conV.(nm), roi(r).xyz, roiRadiusMM);
            b.(nm) = mean(vals, 'omitnan');
        end
        newRow = table( ...
            string(subj), string(roi(r).name), ...
            roi(r).xyz(1), roi(r).xyz(2), roi(r).xyz(3), ...
            b.SimpleSum, b.Optcom, b.Tedana, ...
            b.Optcom - b.SimpleSum, b.Tedana - b.Optcom, b.Tedana - b.SimpleSum, ...
            'VariableNames', {'subject','roi','x','y','z', ...
            'beta_SimpleSum','beta_Optcom','beta_Tedana', ...
            'delta_combination','delta_denoising','delta_total'} ...
            );
        roiTable = [roiTable; newRow]; %#ok<AGROW>
    end
end

roiCsv = fullfile(resultsDir, 'FaceSanity_ROI_FirstLevelContrastValues.csv');
writetable(roiTable, roiCsv);
fprintf('Wrote ROI table: %s\n', roiCsv);

roiStats = compute_roi_paired_stats(roiTable, contrasts);
roiStatsCsv = fullfile(resultsDir, 'FaceSanity_ROI_PairedStats.csv');
writetable(roiStats, roiStatsCsv);
fprintf('Wrote ROI paired stats: %s\n', roiStatsCsv);

%% ======================== FIGURES ======================================
make_roi_paired_figure(roiTable, pipes, figDir, contrastLabel);
make_roi_delta_figure(roiStats, figDir, contrastLabel);
make_second_level_summary_figure(maps, pipes, overlap, figDir);

%% ======================== TEXT SUMMARY =================================
summaryFile = fullfile(resultsDir, 'FaceSanity_InterpretationSummary.txt');
write_interpretation_summary(summaryFile, maps, pipes, overlap, roiStats, ...
    pUnc, pFWE, contrastLabel);

fprintf('\nDONE.\n');
fprintf('Results written to: %s\n', resultsDir);
fprintf('Figures written to: %s\n', figDir);

end

%% =======================================================================
%%                               HELPERS
%% =======================================================================

function secondDir = find_second_level_dir(secondRoot, parentFolder, contrastSubfolder)
% Locate the second-level contrast folder. Expected:
%   secondRoot/parentFolder/contrastSubfolder/SPM.mat
%
% If not found, searches one level down for a folder containing SPM.mat.

candidate = fullfile(secondRoot, parentFolder, contrastSubfolder);
if isfile(fullfile(candidate, 'SPM.mat'))
    secondDir = candidate;
    return;
end

parent = fullfile(secondRoot, parentFolder);
if ~isfolder(parent)
    error('Second-level parent folder not found: %s', parent);
end

d = dir(parent);
d = d([d.isdir]);
for i = 1:numel(d)
    if startsWith(d(i).name, '.'), continue; end
    thisDir = fullfile(parent, d(i).name);
    if isfile(fullfile(thisDir, 'SPM.mat'))
        error(['Expected contrast folder %s not found, but an SPM.mat exists at %s. ' ...
            'Set contrastSubfolder explicitly rather than auto-detecting, to avoid ' ...
            'silently analyzing the wrong contrast.'], ...
            fullfile(secondRoot, parentFolder, contrastSubfolder), thisDir);
    end
end

error('Could not find SPM.mat under %s', parent);
end

function out = analyze_second_level_map(secondDir, conIndex, pipelineName, pUnc, pFWE, resultsDir, figDir)
% Threshold a second-level SPM T-map and write maps/tables/figures.
% PRIMARY (and only) inference threshold: voxel-level FWE p<.05 (SPM RFT).
% No uncorrected step, no extent minimum, no cluster-level correction. The
% region read-out, Dice, three-way conjunction and figures all run on this map.

SPMfile = fullfile(secondDir, 'SPM.mat');
if ~isfile(SPMfile)
    error('Missing SPM.mat: %s', SPMfile);
end
tmp = load(SPMfile, 'SPM');
SPM = tmp.SPM;

tfile = fullfile(secondDir, sprintf('spmT_%04d.nii', conIndex));
if ~isfile(tfile)
    d = dir(fullfile(secondDir, 'spmT_*.nii'));
    if isempty(d)
        error('No spmT image found in %s', secondDir);
    end
    tfile = fullfile(secondDir, d(1).name);
    warning('%s: expected spmT_%04d.nii not found; using %s', pipelineName, conIndex, d(1).name);
end

V = spm_vol(tfile);
Tmap = spm_read_vols(V);
Tmap(~isfinite(Tmap)) = 0;

df = get_spm_df(SPM);

% Voxel-level FWE height threshold (random-field theory). pUnc is unused.
uFWE = NaN;
try
    uFWE = spm_uc(pFWE, df, 'T', SPM.xVol.R, 1, SPM.xVol.S);
catch ME
    warning('%s: could not compute voxel-level FWE threshold: %s', pipelineName, ME.message);
end
if isnan(uFWE)
    error('%s: voxel-level FWE threshold unavailable; cannot run FWE-primary analysis.', pipelineName);
end

% ---- Primary threshold: voxel-level FWE p<.05, no extent -----------------
[thrMap, clusterTable] = threshold_tmap_cluster(Tmap, V, uFWE);
thrPath = fullfile(resultsDir, sprintf('%s_Face_voxelFWE05_thresholdedT.nii', pipelineName));
Vout = V; Vout.fname = thrPath;
spm_write_vol(Vout, thrMap);

% Descriptive per-cluster stats on the FWE map (reported, not used to filter).
[Aatlas, labelMap] = load_aal3_atlas(V, pipelineName);
clusterTable = add_cluster_level_fwe(clusterTable, SPM, df, uFWE);
clusterCsv = fullfile(resultsDir, sprintf('%s_Face_clusters_voxelFWE05.csv', pipelineName));
writetable(clusterTable, clusterCsv);
fprintf('%s: %d voxel-FWE clusters (voxel p_FWE<.05, no extent, %d voxels).\n', ...
    pipelineName, height(clusterTable), nnz(thrMap > 0));

% ---- Region read-out over the FULL FWE map (all suprathreshold voxels) ----
[perClust, perReg] = label_suprathreshold_regions(thrMap, V, clusterTable, ...
    Aatlas, labelMap, pipelineName);
if ~isempty(perClust)
    writetable(perClust, fullfile(resultsDir, sprintf('%s_Face_clusterRegions_voxelFWE05.csv', pipelineName)));
end
if ~isempty(perReg)
    writetable(perReg, fullfile(resultsDir, sprintf('%s_Face_wholeBrainRegions_voxelFWE05.csv', pipelineName)));
end

% ---- Small-volume correction over the Face spheres -----------------------
svcTable = run_svc_aal3(Tmap, V, SPM, df, pipelineName, resultsDir);

% ---- Summary row (FWE-primary) -------------------------------------------
nVoxFWE = nnz(thrMap > 0);
nClust  = height(clusterTable);
peakT = NaN; peakX = NaN; peakY = NaN; peakZ = NaN;
if nClust > 0
    [peakT, idx] = max(clusterTable.peakT);
    peakX = clusterTable.peakX(idx);
    peakY = clusterTable.peakY(idx);
    peakZ = clusterTable.peakZ(idx);
end
summary = table( ...
    string(pipelineName), string(secondDir), string(tfile), df(2), ...
    uFWE, nVoxFWE, nClust, peakT, peakX, peakY, peakZ, ...
    'VariableNames', {'pipeline','secondLevelDir','spmT_file','erdf', ...
        'u_voxelFWE05','nVox_voxelFWE05','nClusters_voxelFWE05','peakT','peakX','peakY','peakZ'} );
writetable(summary, fullfile(resultsDir, sprintf('%s_Face_secondLevelSummary.csv', pipelineName)));

% ---- Figures on the FWE map ----------------------------------------------
make_glass_brain_figure(thrMap, V, pipelineName, ...
    sprintf('%s Face: voxel-FWE p<.05', pipelineName), ...
    fullfile(figDir, sprintf('%s_Face_GlassBrain_FWE.png', pipelineName)));
make_axial_montage_figure(thrMap, V, pipelineName, ...
    sprintf('%s Face: voxel-FWE p<.05', pipelineName), ...
    fullfile(figDir, sprintf('%s_Face_AxialMontage_FWE.png', pipelineName)));

% ---- Output struct (field names kept for downstream compatibility) -------
out = struct();
out.pipeline = pipelineName; out.secondDir = secondDir; out.tfile = tfile;
out.V = V; out.Tmap = Tmap; out.df = df;
out.u001 = uFWE; out.uFWE = uFWE;
out.thrMap001 = thrMap; out.clusterTable001 = clusterTable;
out.thrPath001 = thrPath; out.clusterCsv001 = clusterCsv;
out.thrPathFWE = thrPath; out.clusterTableFWE = clusterTable; out.thrPath005 = thrPath;
out.svcTable = svcTable; out.summary = summary;
end

function svcTable = run_svc_aal3(Tmap, V, SPM, df, pipelineName, resultsDir)
% Small-volume correction over the Face-network spheres -- the SAME ROIs used
% for the amplitude analysis. Each sphere is built on its MNI centre and passed
% to svc_one_roi (proper resels via spm_resels_vol, corrected p via spm_P).
svcTable = empty_svc_table();
if ~isfield(SPM, 'xVol') || ~isfield(SPM.xVol, 'FWHM')
    warning('%s: SPM.xVol.FWHM unavailable; cannot compute SVC.', pipelineName);
    return;
end
FWHM = SPM.xVol.FWHM;
voxPerResel = prod(FWHM);

roiRadiusMM = 8;
svcROI = struct('name', {}, 'xyz', {});
svcROI(end+1) = struct('name','L_FFA','xyz',[-42 -52 -20]);
svcROI(end+1) = struct('name','R_FFA','xyz',[40 -52 -22]);
svcROI(end+1) = struct('name','L_OFA','xyz',[-48 -82 -6]);
svcROI(end+1) = struct('name','R_OFA','xyz',[48 -82 -6]);
svcROI(end+1) = struct('name','L_pSTS','xyz',[-52 -52 6]);
svcROI(end+1) = struct('name','R_pSTS','xyz',[52 -52 6]);
svcROI(end+1) = struct('name','L_Amygdala','xyz',[-20 -8 -14]);
svcROI(end+1) = struct('name','R_Amygdala','xyz',[20 -6 -16]);

[gx, gy, gz] = ndgrid(1:V.dim(1), 1:V.dim(2), 1:V.dim(3));
vsz = sqrt(sum(V.mat(1:3,1:3).^2, 1));
rows = [];
for r = 1:numel(svcROI)
    c   = V.mat \ [svcROI(r).xyz(:); 1];
    dmm = sqrt(((gx-c(1))*vsz(1)).^2 + ((gy-c(2))*vsz(2)).^2 + ((gz-c(3))*vsz(3)).^2);
    roiMask = dmm <= roiRadiusMM;
    rows = svc_one_roi(rows, Tmap, V, df, FWHM, voxPerResel, roiMask, ...
                       svcROI(r).name, pipelineName, NaN);
end

if ~isempty(rows)
    svcTable = rows;
    svcCsv = fullfile(resultsDir, sprintf('%s_Face_SVC_face.csv', pipelineName));
    writetable(svcTable, svcCsv);
    fprintf('%s: wrote SVC table (%d ROIs): %s\n', pipelineName, height(svcTable), svcCsv);
else
    warning('%s: no SVC ROIs resolved.', pipelineName);
end
end

function mask = build_prefix_side_mask(Aatlas, labelMap, token, side)
% Union of all AAL3 labels whose name starts with <token> and ends with side.
mask = false(size(Aatlas));
if isempty(labelMap), return; end
ks = keys(labelMap);
for i = 1:numel(ks)
    nm = ks{i};
    if startsWith(nm, token) && endsWith(nm, side)
        mask = mask | (Aatlas == labelMap(nm));
    end
end
end

function rows = svc_one_roi(rows, Tmap, V, df, FWHM, voxPerResel, roiMask, regName, pipelineName, labIdx) %#ok<INUSL>
% Compute SVC for a single binary ROI mask and append a row.
%
% Same method as SPM's GUI small-volume correction:
%   1. Threshold the T-map at the voxel height (p<.001 unc) first.
%   2. Take the within-ROI peak among suprathreshold voxels.
%   3. Compute the ROI search volume in RESELS with spm_resels_vol on the
%      ROI mask (all four resel terms, using the model FWHM), NOT a 3D-only
%      approximation.
%   4. Corrected peak p via spm_P over the ROI resel count and voxel count.
%
% roiMask is already on the spmT grid (V). FWHM is SPM.xVol.FWHM (voxels).

nVoxROI = nnz(roiMask);
if nVoxROI < 10
    return;
end

% Voxel-height threshold p<.001 (one-tailed T) first.
uHeight = spm_u(0.001, df, 'T');

% Within-ROI peak among suprathreshold voxels.
roiT = Tmap;
roiT(~roiMask) = -Inf;
roiT(roiT <= uHeight) = -Inf;
[peakT, lin] = max(roiT(:));
nSupraInROI = nnz(isfinite(roiT) & roiT > -Inf);

if ~isfinite(peakT) || nSupraInROI == 0
    % No suprathreshold voxel in this ROI at p<.001.
    rows = [rows; table( ...
        string(pipelineName), string(regName), nVoxROI, 0, ...
        NaN, NaN, NaN, NaN, NaN, NaN, 0, ...
        'VariableNames', {'pipeline','roi','nVox_ROI','nSupra_p001', ...
        'peakT','peakX','peakY','peakZ','R_resels3','p_FWE_SVC','survives_svc05'})]; %#ok<AGROW>
    return;
end

[px, py, pz] = ind2sub(size(Tmap), lin);
mni = V.mat * [px; py; pz; 1];

% Proper RESEL count for the ROI search volume: write the mask to a temp
% NIfTI in the functional grid and call spm_resels_vol with the model FWHM.
S_svc = nVoxROI;             % search voxels
Rsvc = [NaN NaN NaN NaN];
pSVC = NaN;
try
    tmpMask = fullfile(tempdir, sprintf('tmp_svc_%s_%s.nii', ...
        char(pipelineName), regexprep(regName, '\s+', '_')));
    Vtmp = struct('fname', tmpMask, 'dim', V.dim, 'mat', V.mat, ...
        'dt', [spm_type('uint8') 0], 'pinfo', [1;0;0], 'n', [1 1], ...
        'descrip', 'tmp SVC mask');
    Vtmp = spm_create_vol(Vtmp);
    spm_write_vol(Vtmp, double(roiMask));
    Rsvc = spm_resels_vol(spm_vol(tmpMask), FWHM)';
    if exist(tmpMask, 'file'), delete(tmpMask); end
    % Corrected peak p over the ROI search volume.
    pSVC = spm_P(1, 0, peakT, df, 'T', Rsvc, 1, S_svc);
catch ME
    warning('%s %s: SVC resel/p computation failed: %s', pipelineName, regName, ME.message);
end

survives = double(isfinite(pSVC) && pSVC < 0.05);

rows = [rows; table( ...
    string(pipelineName), string(regName), nVoxROI, nSupraInROI, ...
    peakT, mni(1), mni(2), mni(3), Rsvc(4), pSVC, survives, ...
    'VariableNames', {'pipeline','roi','nVox_ROI','nSupra_p001', ...
    'peakT','peakX','peakY','peakZ','R_resels3','p_FWE_SVC','survives_svc05'})]; %#ok<AGROW>
end

function T = empty_svc_table()
T = table('Size', [0 11], ...
    'VariableTypes', {'string','string','double','double','double','double','double','double','double','double','double'}, ...
    'VariableNames', {'pipeline','roi','nVox_ROI','nSupra_p001','peakT','peakX','peakY','peakZ','R_resels3','p_FWE_SVC','survives_svc05'});
end

function A = resample_label_to_ref(Va, Vref)
% Nearest-neighbour resample of a label volume onto the reference grid.
dimRef = Vref.dim(1:3);
[xi, yi, zi] = ndgrid(1:dimRef(1), 1:dimRef(2), 1:dimRef(3));
xyz1 = [xi(:)'; yi(:)'; zi(:)'; ones(1, numel(xi))];
world = Vref.mat * xyz1;
voxA = Va.mat \ world;
vals = spm_sample_vol(Va, voxA(1,:), voxA(2,:), voxA(3,:), 0); % NN
A = reshape(round(vals), dimRef);
end

function P = resample_continuous_to_ref(Vsrc, Vref)
% Trilinear resample of a continuous (probability) volume onto ref grid.
dimRef = Vref.dim(1:3);
[xi, yi, zi] = ndgrid(1:dimRef(1), 1:dimRef(2), 1:dimRef(3));
xyz1 = [xi(:)'; yi(:)'; zi(:)'; ones(1, numel(xi))];
world = Vref.mat * xyz1;
voxS = Vsrc.mat \ world;
vals = spm_sample_vol(Vsrc, voxS(1,:), voxS(2,:), voxS(3,:), 1); % trilinear
P = reshape(vals, dimRef);
end

function m = read_aal3_labels(labelTxt)
m = containers.Map('KeyType','char','ValueType','double');
if isempty(labelTxt) || ~isfile(labelTxt)
    return;
end
fid = fopen(labelTxt, 'r');
if fid < 0, return; end
C = textscan(fid, '%s', 'Delimiter', '\n', 'Whitespace', '');
fclose(fid);
lines = C{1};
for i = 1:numel(lines)
    parts = regexp(strtrim(lines{i}), '\s+', 'split');
    if numel(parts) >= 2
        idxNum = str2double(parts{1});
        if ~isnan(idxNum)
            m(parts{2}) = idxNum;
        else
            idxNum2 = str2double(parts{end});
            if ~isnan(idxNum2)
                m(parts{2}) = idxNum2;
            end
        end
    end
end
end

function idx = lookup_label_index(labelMap, regName, labelTxt) %#ok<INUSD>
idx = NaN;
if ~isempty(labelMap) && isKey(labelMap, regName)
    idx = labelMap(regName);
    return;
end
if ~isempty(labelMap)
    ks = keys(labelMap);
    for i = 1:numel(ks)
        if strcmpi(ks{i}, regName)
            idx = labelMap(ks{i});
            return;
        end
    end
end
end

function df = get_spm_df(SPM)
try
    erdf = SPM.xX.erdf;
catch
    erdf = NaN;
end

if isnan(erdf)
    try
        erdf = SPM.xX.erdf;
    catch
        erdf = 30; % conservative fallback; should rarely be used
        warning('Could not read SPM.xX.erdf; using fallback df=30.');
    end
end

df = [1 erdf];
end

function [thrMap, clusterTable] = threshold_tmap_cluster(Tmap, V, u)
% Apply voxel threshold u to the positive T-map and label connected clusters.
% No extent threshold: every suprathreshold voxel is kept.

mask = Tmap > u;
idx = find(mask);

thrMap = zeros(size(Tmap));

if isempty(idx)
    clusterTable = empty_cluster_table();
    return;
end

[x, y, z] = ind2sub(size(Tmap), idx);
XYZvox = [x y z]';

try
    % 18-connectivity is SPM's default for spm_clusters and matches the
    % SPM Results table. Pass it explicitly so the fallback agrees.
    labels = spm_clusters(XYZvox, 18);
catch
    labels = connected_components_fallback(mask, idx);
end

uniqueLabels = unique(labels(:))';
rows = [];

for c = uniqueLabels
    thisIdx = idx(labels == c);
    k = numel(thisIdx);


    vals = Tmap(thisIdx);
    [peakT, imax] = max(vals);
    peakLin = thisIdx(imax);
    [px, py, pz] = ind2sub(size(Tmap), peakLin);
    mni = V.mat * [px; py; pz; 1];

    thrMap(thisIdx) = Tmap(thisIdx);

    row = table( ...
        double(c), double(k), double(peakT), ...
        double(mni(1)), double(mni(2)), double(mni(3)), ...
        double(px), double(py), double(pz), ...
        'VariableNames', {'clusterID','extent_vox','peakT','peakX','peakY','peakZ','peakI','peakJ','peakK'} ...
        );

    rows = [rows; row]; %#ok<AGROW>
end

if isempty(rows)
    clusterTable = empty_cluster_table();
else
    clusterTable = sortrows(rows, 'peakT', 'descend');
end
end

function T = empty_cluster_table()
T = table( ...
    zeros(0,1), zeros(0,1), zeros(0,1), ...
    zeros(0,1), zeros(0,1), zeros(0,1), ...
    zeros(0,1), zeros(0,1), zeros(0,1), ...
    'VariableNames', {'clusterID','extent_vox','peakT','peakX','peakY','peakZ','peakI','peakJ','peakK'} ...
    );
end

function labels = connected_components_fallback(mask, idx)
% Fallback connected components, 18-connectivity to match spm_clusters.
CC = bwconncomp(mask, 18);
labelsFull = zeros(size(mask));
for i = 1:CC.NumObjects
    labelsFull(CC.PixelIdxList{i}) = i;
end
labels = labelsFull(idx);
end

function make_glass_brain_figure(thrMap, V, pipelineName, titleStr, outPng)
idx = find(thrMap > 0);
fig = figure('Color','w','Position',[100 100 800 600], 'Visible','off');

if isempty(idx)
    text(0.5,0.5,sprintf('%s: no suprathreshold voxels', pipelineName), ...
        'HorizontalAlignment','center','FontSize',16);
    axis off;
else
    [x,y,z] = ind2sub(size(thrMap), idx);
    XYZ = [x y z]';
    Z = thrMap(idx)';
    spm_mip(Z, XYZ, V.mat);
    title(titleStr, 'Interpreter','none');
end

exportgraphics(fig, outPng, 'Resolution', 300);
try
    % Dense raster-like content; image-content PDF avoids the slow-
    % vectorization warning and produces a smaller file.
    exportgraphics(fig, strrep(outPng,'.png','.pdf'), 'ContentType','image', 'Resolution', 300);
catch
end
close(fig);
end

function make_axial_montage_figure(thrMap, V, pipelineName, titleStr, outPng)
% Simple axial montage of thresholded T-values.
% This is not anatomical-overlay quality, but is useful for pipeline comparison.

zMNI = [-30 -20 -10 0 10 20 30 40 50];
n = numel(zMNI);

fig = figure('Color','w','Position',[100 100 1200 500], 'Visible','off');
tiledlayout(2, ceil(n/2), 'TileSpacing','compact', 'Padding','compact');

maxVal = max(thrMap(:));
if maxVal <= 0 || isnan(maxVal)
    maxVal = 1;
end

for i = 1:n
    nexttile;
    vox = inv(V.mat) * [0; 0; zMNI(i); 1]; %#ok<MINV>
    k = round(vox(3));
    if k < 1 || k > size(thrMap,3)
        imagesc(zeros(size(thrMap,1), size(thrMap,2)));
        axis image off;
        title(sprintf('z=%d out', zMNI(i)));
        continue;
    end

    sl = squeeze(thrMap(:,:,k));
    imagesc(rot90(sl));
    axis image off;
    title(sprintf('z=%d', zMNI(i)));
    clim([0 maxVal]);
    colormap(gca, hot);
end

sgtitle(titleStr, 'Interpreter','none');
cb = colorbar;
cb.Layout.Tile = 'east';
ylabel(cb, 'T');

exportgraphics(fig, outPng, 'Resolution', 300);
try
    % Dense raster-like content; image-content PDF avoids the slow-
    % vectorization warning and produces a smaller file.
    exportgraphics(fig, strrep(outPng,'.png','.pdf'), 'ContentType','image', 'Resolution', 300);
catch
end
close(fig);
end

function overlap = compare_thresholded_maps_multi(maps, contrasts, resultsDir, figDir)
% Three-arm comparison of the suprathreshold (voxel-FWE p<.05) Face maps:
%   (a) pairwise Dice for each contrast (combination/denoising/total),
%   (b) a labelled 3-way conjunction NIfTI (bitmask SS=1, Optcom=2, Tedana=4,
%       so 3=SS&Opt, 5=SS&Ted, 6=Opt&Ted, 7=all three),
%   (c) a conjunction count table and figure.

% pairwise Dice per contrast
rows = [];
for c = 1:numel(contrasts)
    hi = contrasts(c).hi; lo = contrasts(c).lo;
    mHi = maps(hi); mLo = maps(lo);
    P = mLo.thrMap001 > 0; Q = mHi.thrMap001 > 0;
    if ~isequal(size(P), size(Q))
        warning('Maps differ in size for %s vs %s; skipping overlap.', hi, lo);
        continue;
    end
    nP = nnz(P); nQ = nnz(Q); nI = nnz(P & Q); nU = nnz(P | Q);
    dice = 2*nI / max(nP+nQ, eps);
    rows = [rows; table(string(contrasts(c).label), string(lo), string(hi), ...
        nP, nQ, nI, nU, dice, ...
        'VariableNames', {'contrast','lo','hi','nVox_lo','nVox_hi','nVox_overlap','nVox_union','Dice'})]; %#ok<AGROW>
end
if isempty(rows)
    overlap = table();
else
    overlap = rows;
    writetable(overlap, fullfile(resultsDir, 'FaceSanity_ThresholdedMapOverlap.csv'));
end

% binary suprathreshold masks for all three arms
SS = maps('SimpleSum'); OP = maps('Optcom'); TE = maps('Tedana');
A = SS.thrMap001 > 0; O = OP.thrMap001 > 0; B = TE.thrMap001 > 0;
sizesOK = isequal(size(A), size(O)) && isequal(size(O), size(B));

if sizesOK
    % labelled conjunction map (bitmask)
    labelMap = zeros(size(A));
    labelMap(A) = labelMap(A) + 1;
    labelMap(O) = labelMap(O) + 2;
    labelMap(B) = labelMap(B) + 4;
    Vout = SS.V; Vout.fname = fullfile(resultsDir, 'FaceSanity_ThresholdedMap_3way_LabelMap.nii');
    try, Vout.dt = [spm_type('int16') 0]; catch, end
    spm_write_vol(Vout, labelMap);

    cnt = table( nnz(A & ~O & ~B), nnz(~A & O & ~B), nnz(~A & ~O & B), ...
        nnz(A & O & ~B), nnz(A & ~O & B), nnz(~A & O & B), nnz(A & O & B), ...
        'VariableNames', {'SimpleSum_only','Optcom_only','Tedana_only', ...
        'SS_and_Opt','SS_and_Ted','Opt_and_Ted','all_three'});
    writetable(cnt, fullfile(resultsDir, 'FaceSanity_ThresholdedMap_3way_Conjunction.csv'));
else
    warning('Arms have different map sizes; skipping 3-way conjunction map.');
end

% figure: per-arm extent + conjunction breakdown
names = {'SimpleSum','Optcom','Tedana'};
ext = [nnz(A) nnz(O) nnz(B)];
fig = figure('Color','w','Position',[100 100 980 430], 'Visible','off');
tiledlayout(1,2,'TileSpacing','compact','Padding','compact');
nexttile;
bar(ext); set(gca,'XTickLabel',names); ylabel('Suprathreshold voxels (p<.001)');
title('Face contrast extent by arm'); box off;
nexttile;
if sizesOK
    cvals = [nnz(A & ~O & ~B), nnz(~A & O & ~B), nnz(~A & ~O & B), ...
             nnz(A & O & ~B), nnz(A & ~O & B), nnz(~A & O & B), nnz(A & O & B)];
    bar(cvals);
    set(gca,'XTick',1:7,'XTickLabel',{'SS','Opt','Ted','SS&Opt','SS&Ted','Opt&Ted','all'});
    xtickangle(30); ylabel('Voxels'); title('Suprathreshold conjunction'); box off;
else
    axis off; text(0.1,0.5,'Conjunction skipped (size mismatch)');
end
exportgraphics(fig, fullfile(figDir, 'FaceSanity_ThresholdedVoxelCounts.png'), 'Resolution', 300);
try, exportgraphics(fig, fullfile(figDir, 'FaceSanity_ThresholdedVoxelCounts.pdf'), 'ContentType','vector'); catch, end
close(fig);
end

function vals = extract_sphere_values(Y, V, xyzMNI, radiusMM)
% Extract finite voxel values within a sphere centered at xyzMNI.

dims = size(Y);
[xg, yg, zg] = ndgrid(1:dims(1), 1:dims(2), 1:dims(3));
vox = [xg(:)'; yg(:)'; zg(:)'; ones(1,numel(xg))];
mni = V.mat * vox;
dist = sqrt(sum((mni(1:3,:) - xyzMNI(:)).^2, 1));
mask = dist <= radiusMM;

vals = Y(mask);
vals = vals(isfinite(vals));
end

function roiStats = compute_roi_paired_stats(roiTable, contrasts)
roiNames = unique(roiTable.roi, 'stable');
roiStats = table();
for r = 1:numel(roiNames)
    T = roiTable(roiTable.roi == roiNames(r), :);
    for c = 1:numel(contrasts)
        hi = contrasts(c).hi; lo = contrasts(c).lo;
        x = T.(['beta_' lo]); y = T.(['beta_' hi]);
        ok = isfinite(x) & isfinite(y); x = x(ok); y = y(ok); d = y - x;
        if numel(d) < 3, continue; end
        [~, ptt, ~, statsT] = ttest(y, x);
        try, psr = signrank(y, x); catch, psr = NaN; end
        dz = mean(d,'omitnan') / std(d,'omitnan');
        newRow = table( roiNames(r), string(contrasts(c).label), numel(d), ...
            mean(x,'omitnan'), mean(y,'omitnan'), mean(d,'omitnan'), median(d,'omitnan'), ...
            statsT.tstat, ptt, psr, dz, ...
            'VariableNames', {'roi','contrast','n','mean_lo','mean_hi','mean_delta','median_delta','paired_t','paired_t_p','signrank_p','cohens_dz'} );
        roiStats = [roiStats; newRow]; %#ok<AGROW>
    end
end
end

function make_roi_paired_figure(roiTable, pipes, figDir, contrastLabel)
roiNames = unique(roiTable.roi, 'stable');
nR = numel(roiNames); nP = numel(pipes); armNames = {pipes.name};
fig = figure('Color','w','Position',[100 100 1500 750], 'Visible','off');
tiledlayout(2, ceil(nR/2), 'TileSpacing','compact', 'Padding','compact');
for r = 1:nR
    nexttile;
    T = roiTable(roiTable.roi == roiNames(r), :);
    M = nan(height(T), nP);
    for p = 1:nP, M(:,p) = T.(['beta_' pipes(p).name]); end
    hold on;
    for i = 1:size(M,1)
        plot(1:nP, M(i,:), '-o', 'Color',[0.7 0.7 0.7], ...
            'MarkerFaceColor',[0.2 0.2 0.2], 'MarkerSize',3);
    end
    mu = mean(M,1,'omitnan'); se = std(M,0,1,'omitnan') ./ sqrt(sum(isfinite(M),1));
    errorbar(1:nP, mu, se, 'k', 'LineWidth',2, 'CapSize',8);
    xlim([0.7 nP+0.3]); set(gca,'XTick',1:nP,'XTickLabel',armNames);
    ylabel('First-level contrast value'); title(char(roiNames(r)), 'Interpreter','none'); box off;
end
sgtitle(sprintf('%s contrast: canonical face-network ROIs', contrastLabel), 'Interpreter','none');
exportgraphics(fig, fullfile(figDir, 'FaceSanity_ROI_PairedContrastValues.png'), 'Resolution', 300);
try, exportgraphics(fig, fullfile(figDir, 'FaceSanity_ROI_PairedContrastValues.pdf'), 'ContentType','vector'); catch, end
close(fig);
end

function make_roi_delta_figure(roiStats, figDir, contrastLabel)
roiNames = unique(roiStats.roi, 'stable');
clabs = unique(roiStats.contrast, 'stable');
nR = numel(roiNames); nC = numel(clabs);
M = nan(nR, nC);
for i = 1:nR
    for j = 1:nC
        row = roiStats(roiStats.roi==roiNames(i) & roiStats.contrast==clabs(j), :);
        if ~isempty(row), M(i,j) = row.mean_delta(1); end
    end
end
fig = figure('Color','w','Position',[100 100 1000 480], 'Visible','off');
bar(M, 'grouped'); hold on; yline(0,'k--');
set(gca,'XTick',1:nR,'XTickLabel',cellstr(roiNames)); xtickangle(45);
ylabel('Mean beta difference'); legend(cellstr(clabs), 'Box','off', 'Location','best');
title(sprintf('%s contrast: ROI-level step differences', contrastLabel), 'Interpreter','none'); box off;
exportgraphics(fig, fullfile(figDir, 'FaceSanity_ROI_MeanDelta_byContrast.png'), 'Resolution', 300);
try, exportgraphics(fig, fullfile(figDir, 'FaceSanity_ROI_MeanDelta_byContrast.pdf'), 'ContentType','vector'); catch, end
close(fig);
end

function make_second_level_summary_figure(maps, pipes, overlap, figDir) %#ok<INUSD>
nP = numel(pipes); armNames = {pipes.name};
ext = zeros(1,nP); pk = zeros(1,nP);
for p = 1:nP, m = maps(pipes(p).name); ext(p) = m.summary.nVox_voxelFWE05; pk(p) = m.summary.peakT; end
fig = figure('Color','w','Position',[100 100 1000 500], 'Visible','off');
tiledlayout(1,2,'TileSpacing','compact','Padding','compact');
nexttile; bar(ext); set(gca,'XTickLabel',armNames); ylabel('Suprathreshold voxels');
title('Face contrast extent: voxel-FWE p<.05'); box off;
nexttile; bar(pk); set(gca,'XTickLabel',armNames); ylabel('Peak T');
title('Peak response by arm'); box off;
exportgraphics(fig, fullfile(figDir, 'FaceSanity_SecondLevelSummary.png'), 'Resolution', 300);
try, exportgraphics(fig, fullfile(figDir, 'FaceSanity_SecondLevelSummary.pdf'), 'ContentType','vector'); catch, end
close(fig);
end

function write_interpretation_summary(summaryFile, maps, pipes, overlap, roiStats, pUnc, pFWE, contrastLabel)
fid = fopen(summaryFile, 'w');
if fid == -1, warning('Could not write summary file.'); return; end
fprintf(fid, 'Face sanity comparison (3 arms): %s contrast\n', contrastLabel);
fprintf(fid, '=============================================\n\n');
fprintf(fid, 'Thresholds: voxel p<%.4f unc, no extent cut; voxel FWE<%.3f when computable.\n\n', pUnc, pFWE);
for p = 1:numel(pipes)
    m = maps(pipes(p).name);
    fprintf(fid, 'Second-level %s:\n', pipes(p).name);
    fprintf(fid, '  Voxels voxel-FWE p<.05: %d\n', m.summary.nVox_voxelFWE05);
    fprintf(fid, '  Clusters voxel-FWE p<.05: %d\n', m.summary.nClusters_voxelFWE05);
    fprintf(fid, '  Peak T: %.3f at [%.1f %.1f %.1f]\n\n', ...
        m.summary.peakT, m.summary.peakX, m.summary.peakY, m.summary.peakZ);
end
if ~isempty(overlap)
    fprintf(fid, 'Pairwise thresholded-map Dice:\n');
    for i = 1:height(overlap)
        fprintf(fid, '  %s (%s vs %s): Dice=%.3f (overlap %d / union %d)\n', ...
            overlap.contrast(i), overlap.hi(i), overlap.lo(i), overlap.Dice(i), ...
            overlap.nVox_overlap(i), overlap.nVox_union(i));
    end
    fprintf(fid, '\n');
end
fprintf(fid, 'ROI paired comparisons (by contrast):\n');
for i = 1:height(roiStats)
    fprintf(fid, '  %s [%s]: mean delta=%.4f, t=%.3f, p=%.4g, dz=%.3f\n', ...
        roiStats.roi(i), roiStats.contrast(i), roiStats.mean_delta(i), ...
        roiStats.paired_t(i), roiStats.paired_t_p(i), roiStats.cohens_dz(i));
end
fclose(fid);
end


%% =======================================================================
%%   NEUROSYNTH META-ANALYTIC REFERENCE COMPARISON
%% =======================================================================
function compare_maps_to_neurosynth(maps, pipes, nsFile, term, posThresh, resultsDir, figDir)
% Compare each arm's suprathreshold (voxel-FWE p<.05) map, and its continuous
% T-map, against an independent Neurosynth association-test z reference.
%
% Metrics per arm:
%   Dice, Jaccard, overlap/union of the thresholded arm mask vs the
%   binarized reference (z>posThresh);
%   sensitivity = fraction of reference voxels recovered by the arm map;
%   precision   = fraction of the arm map lying inside the reference;
%   Pearson r and Spearman rho of the arm T-map vs reference z, computed
%   (a) over a common in-brain mask shared by all arms (arm-independent
%       support, so r is comparable across arms), and
%   (b) within the reference mask (does arm-T track the meta-analytic
%       gradient inside the canonical network).
%
% The reference is gzipped; it is decompressed to a temp .nii, read, and
% trilinearly resampled onto the spmT grid (identical across arms).

if isempty(nsFile)
    fprintf('Neurosynth: no reference map set; skipping.\n');
    return;
end
if ~isfile(nsFile)
    warning('Neurosynth reference not found: %s', nsFile);
    return;
end

armNames = {pipes.name};
refArm   = maps(armNames{1});
Vref     = refArm.V;

% ---- decompress + resample reference onto the spmT grid -----------------
tmpRoot = tempname; mkdir(tmpRoot);
cleaner = onCleanup(@() rmdir(tmpRoot, 's'));
if endsWith(lower(nsFile), '.gz')
    gz = gunzip(nsFile, tmpRoot);
    nsNii = gz{1};
else
    nsNii = nsFile;
end
Vns  = spm_vol(nsNii);
refZ = resample_continuous_to_ref(Vns, Vref);   % z on spmT grid
refZ(~isfinite(refZ)) = 0;
refMask = refZ > posThresh;                      % binarized reference

% save the resampled/binarized reference for QC
Vout = Vref; Vout.fname = fullfile(resultsDir, ...
    sprintf('%sSanity_Neurosynth_%s_ref_on_grid.nii', 'Face', term));
try, Vout.dt = [spm_type('uint8') 0]; catch, end
spm_write_vol(Vout, double(refMask));

% ---- common in-brain support shared by all arms (arm-independent) -------
brainMask = true(size(refZ));
for p = 1:numel(armNames)
    m = maps(armNames{p});
    brainMask = brainMask & isfinite(m.Tmap) & (m.Tmap ~= 0);
end

nRef = nnz(refMask);
rows = table();
for p = 1:numel(armNames)
    m = maps(armNames{p});
    A = m.thrMap001 > 0;                         % arm suprathreshold mask

    nA = nnz(A);
    nI = nnz(A & refMask);
    nU = nnz(A | refMask);
    dice    = 2*nI / max(nA + nRef, eps);
    jaccard = nI / max(nU, eps);
    sens    = nI / max(nRef, eps);               % reference recovered
    prec    = nI / max(nA, eps);                 % arm map inside reference

    % correlation over common brain mask (arm-comparable)
    t = m.Tmap(brainMask); z = refZ(brainMask);
    ok = isfinite(t) & isfinite(z);
    [rP_b, rS_b] = corr_pair(t(ok), z(ok));

    % correlation within the reference mask (within-network gradient)
    tr = m.Tmap(refMask); zr = refZ(refMask);
    okr = isfinite(tr) & isfinite(zr);
    [rP_r, rS_r] = corr_pair(tr(okr), zr(okr));

    rows = [rows; table( string(armNames{p}), string(term), nA, nRef, nI, nU, ...
        dice, jaccard, sens, prec, rP_b, rS_b, rP_r, rS_r, ...
        'VariableNames', {'arm','term','nVox_arm','nVox_ref','nVox_overlap', ...
        'nVox_union','Dice','Jaccard','sensitivity','precision', ...
        'pearson_r_brain','spearman_rho_brain','pearson_r_inref','spearman_rho_inref'})]; %#ok<AGROW>
end

nsCsv = fullfile(resultsDir, sprintf('%sSanity_NeurosynthComparison_%s.csv', 'Face', term));
writetable(rows, nsCsv);
fprintf('Wrote %s\n', nsCsv); disp(rows);

% ---- figure: Dice and sensitivity/precision by arm ---------------------
fig = figure('Color','w','Position',[100 100 1000 430], 'Visible','off');
tiledlayout(1,2,'TileSpacing','compact','Padding','compact');
nexttile;
bar(rows.Dice); set(gca,'XTickLabel',cellstr(rows.arm)); ylabel('Dice');
title(sprintf('Face map vs Neurosynth "%s": overlap', term), ...
    'Interpreter','none'); box off; ylim([0 1]);
nexttile;
bar([rows.sensitivity rows.precision]); set(gca,'XTickLabel',cellstr(rows.arm));
ylabel('Fraction'); legend({'sensitivity','precision'},'Box','off','Location','best');
title('Reference recovery by arm'); box off; ylim([0 1]);
exportgraphics(fig, fullfile(figDir, ...
    sprintf('FaceSanity_Neurosynth_%s.png', term)), 'Resolution', 300);
exportgraphics(fig, fullfile(figDir, ...
    sprintf('FaceSanity_Neurosynth_%s.pdf', term)), 'ContentType','vector');
close(fig);
end

function [rP, rS] = corr_pair(a, b)
% Pearson (base MATLAB) and Spearman (Stats toolbox if present) for two vectors.
rP = NaN; rS = NaN;
if numel(a) < 3, return; end
C = corrcoef(a, b); rP = C(1,2);
if exist('corr','file')
    try, rS = corr(a, b, 'type', 'Spearman'); catch, rS = NaN; end
else
    [~, ia] = sort(a); ra = zeros(size(a)); ra(ia) = 1:numel(a);
    [~, ib] = sort(b); rb = zeros(size(b)); rb(ib) = 1:numel(b);
    C2 = corrcoef(ra, rb); rS = C2(1,2);
end
end

% =========================================================================
% WHOLE-BRAIN CLUSTER-LEVEL FWE AND ANATOMICAL LABELLING
% =========================================================================

function clusterTable = add_cluster_level_fwe(clusterTable, SPM, df, u)
% Attach exact cluster-level and peak-level FWE p-values to a cluster table,
% using SPM's random field theory, the same machinery behind the Results
% table.
%
%   u  is the cluster-defining threshold actually used for this table.
%
% spm_P(c, k_resels, Z, df, STAT, R, n, S) returns [corrected uncorrected].
% Passing k_resels = 0 asks for a peak-level result at height Z; passing a
% positive extent asks for a cluster-level result at threshold Z.

if isempty(clusterTable) || height(clusterTable) == 0
    clusterTable = attach_empty_inference(clusterTable);
    return;
end

R    = SPM.xVol.R;
S    = SPM.xVol.S;
FWHM = SPM.xVol.FWHM;
DIM  = SPM.xVol.DIM;

% voxels -> resels, over the dimensions that actually exist
V2R = 1 / prod(FWHM(DIM(:)' > 1));

n = height(clusterTable);
cluster_pFWE = nan(n,1);
cluster_pUnc = nan(n,1);
peak_pFWE    = nan(n,1);
peak_pUnc    = nan(n,1);

for i = 1:n
    k = clusterTable.extent_vox(i);
    [Pk, Pkun] = spm_P(1, k * V2R, u, df, 'T', R, 1, S);
    cluster_pFWE(i) = Pk;
    cluster_pUnc(i) = Pkun;

    Z = clusterTable.peakT(i);
    [Pp, Ppun] = spm_P(1, 0, Z, df, 'T', R, 1, S);
    peak_pFWE(i) = Pp;
    peak_pUnc(i) = Ppun;
end

clusterTable.cluster_pFWE = cluster_pFWE;
clusterTable.cluster_pUnc = cluster_pUnc;
clusterTable.peak_pFWE    = peak_pFWE;
clusterTable.peak_pUnc    = peak_pUnc;
clusterTable.cluster_survives_FWE05 = cluster_pFWE < 0.05;
clusterTable.peak_survives_FWE05    = peak_pFWE < 0.05;
end


function T = attach_empty_inference(T)
T.cluster_pFWE = zeros(0,1);
T.cluster_pUnc = zeros(0,1);
T.peak_pFWE    = zeros(0,1);
T.peak_pUnc    = zeros(0,1);
T.cluster_survives_FWE05 = false(0,1);
T.peak_survives_FWE05    = false(0,1);
end


function [Aatlas, labelMap] = load_aal3_atlas(V, pipelineName)
% Resolve AAL3 and resample it onto the statistical map's grid.
% Returns empty when the atlas cannot be found, so callers can skip cleanly.

Aatlas = [];
labelMap = containers.Map('KeyType','double','ValueType','char');

atlasNii = which('AAL3v1.nii');
if isempty(atlasNii)
    f = dir(fullfile(fileparts(which('spm')), '**', 'AAL3v1.nii'));
    if ~isempty(f), atlasNii = fullfile(f(1).folder, f(1).name); end
end
if isempty(atlasNii)
    warning('%s: AAL3v1.nii not found; whole-brain region labelling skipped.', pipelineName);
    return;
end

labelTxt = which('AAL3v1.nii.txt');
if isempty(labelTxt), labelTxt = which('AAL3v1.txt'); end

Va = spm_vol(atlasNii);
Aatlas = resample_label_to_ref(Va, V);

% read_aal3_labels returns NAME -> INDEX, which is what the SVC code needs.
% Labelling a map requires the opposite direction, so it is inverted here.
% Without the label file, regions are reported by numeric index.
nameToIdx = read_aal3_labels(labelTxt);
if isempty(nameToIdx) || nameToIdx.Count == 0
    warning(['%s: AAL3 label text file not found or empty (looked for ' ...
             'AAL3v1.nii.txt and AAL3v1.txt on the MATLAB path). Regions will ' ...
             'be reported by numeric index only.'], pipelineName);
    return;
end

ks = keys(nameToIdx);
for ii = 1:numel(ks)
    labelMap(double(nameToIdx(ks{ii}))) = ks{ii};
end
fprintf('%s: AAL3 label table loaded, %d regions available for labelling.\n', ...
    pipelineName, labelMap.Count);
end


function [perCluster, perRegion] = label_suprathreshold_regions(thrMap, V, clusterTable, ...
                                                                Aatlas, labelMap, pipelineName)
% Tabulate which anatomical regions the suprathreshold voxels occupy.
%
% Two tables come back:
%   perCluster : one row per cluster x region, with the voxel count that
%                cluster contributes to that region and the share of the
%                cluster it represents.
%   perRegion  : one row per region, pooling every surviving cluster, with
%                the share of the region covered.
%
% Peak coordinates alone are close to uninformative when a single cluster
% holds most of the map, which is the situation in both benchmarks here.

perCluster = table();
perRegion  = table();

if isempty(Aatlas) || isempty(clusterTable) || height(clusterTable) == 0
    return;
end

mask = thrMap > 0;
if ~any(mask(:)), return; end

idx = find(mask);
[x, y, z] = ind2sub(size(thrMap), idx);
XYZvox = [x y z]';

try
    labels = spm_clusters(XYZvox, 18);
catch
    labels = connected_components_fallback(mask, idx);
end

% Map each retained cluster in the table to its label in this thresholded map
% by matching the peak voxel, which is unique to that cluster.
rowsC = [];
allLabels = unique(labels(:))';

for ci = 1:height(clusterTable)
    peakLin = sub2ind(size(thrMap), clusterTable.peakI(ci), ...
                      clusterTable.peakJ(ci), clusterTable.peakK(ci));
    hit = find(idx == peakLin, 1);
    if isempty(hit), continue; end
    thisLabel = labels(hit);
    thisIdx = idx(labels == thisLabel);

    regs = Aatlas(thisIdx);
    ureg = unique(regs(:))';
    ureg = ureg(ureg > 0);

    for rr = ureg
        nvox = sum(regs == rr);
        if isKey(labelMap, double(rr))
            rname = labelMap(double(rr));
        else
            rname = sprintf('label_%d', rr);
        end
        rowsC = [rowsC; table( ...
            clusterTable.clusterID(ci), clusterTable.extent_vox(ci), ...
            clusterTable.peakT(ci), string(rname), double(nvox), ...
            100*double(nvox)/double(numel(thisIdx)), ...
            'VariableNames', {'clusterID','cluster_extent_vox','cluster_peakT', ...
                              'region','voxels_in_region','pct_of_cluster'})]; %#ok<AGROW>
    end
end

if ~isempty(rowsC)
    perCluster = sortrows(rowsC, {'clusterID','voxels_in_region'}, {'ascend','descend'});
end

% ---- whole-map summary, pooling clusters -------------------------------
regsAll = Aatlas(idx);
uregAll = unique(regsAll(:))';
uregAll = uregAll(uregAll > 0);
rowsR = [];

for rr = uregAll
    nvox = sum(regsAll == rr);
    regionSize = sum(Aatlas(:) == rr);
    if isKey(labelMap, double(rr))
        rname = labelMap(double(rr));
    else
        rname = sprintf('label_%d', rr);
    end
    rowsR = [rowsR; table(string(rname), double(nvox), double(regionSize), ...
        100*double(nvox)/double(regionSize), ...
        'VariableNames', {'region','suprathreshold_voxels','region_size_vox','pct_of_region'})]; %#ok<AGROW>
end

if ~isempty(rowsR)
    perRegion = sortrows(rowsR, 'suprathreshold_voxels', 'descend');
end

fprintf('%s: labelled %d regions across %d suprathreshold voxels.\n', ...
    pipelineName, height(perRegion), numel(idx));
end


function thrOut = restrict_map_to_clusters(thrMap, keepTable)
% Zero every voxel that does not belong to one of the clusters in keepTable.
% Clusters are re-identified by connectivity and matched through their peak
% voxel, which is unique to the cluster that contains it.

thrOut = zeros(size(thrMap));
if isempty(keepTable) || height(keepTable) == 0
    return;
end

mask = thrMap > 0;
idx = find(mask);
if isempty(idx), return; end

[x, y, z] = ind2sub(size(thrMap), idx);
try
    labels = spm_clusters([x y z]', 18);
catch
    labels = connected_components_fallback(mask, idx);
end

for i = 1:height(keepTable)
    peakLin = sub2ind(size(thrMap), keepTable.peakI(i), keepTable.peakJ(i), keepTable.peakK(i));
    hit = find(idx == peakLin, 1);
    if isempty(hit), continue; end
    keepIdx = idx(labels == labels(hit));
    thrOut(keepIdx) = thrMap(keepIdx);
end
end