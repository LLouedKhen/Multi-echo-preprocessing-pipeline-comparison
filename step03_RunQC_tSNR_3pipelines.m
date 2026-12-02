function PB_compare_pipelines_QC_publication_FIXED()
% PB_compare_pipelines_QC_publication
%
% Publication-oriented QC comparison for PreddiBrains preprocessing pipelines.
%
% Compares:
%   Pipeline A: SimpleSum / ClassicPreproc
%       - usually an SPM-style 3D NIfTI series, e.g. s8STCPBFAwbuacomb_0001.nii
%
%   Pipeline B: Tedana / ME-ICA
%       - usually one denoised 4D NIfTI, e.g. TED...desc-denoised_bold.nii(.gz)
%
% Main outputs:
%   PipelineQC/Results/
%       RunLevel_QC_metrics.csv
%       PairedStats_QC_metrics.csv
%       VarianceTests_QC_metrics.csv
%       OutlierFlags_QC_metrics.csv
%       ExclusionCandidates_QC_metrics.csv
%       RunLevel_QC_metrics.mat
%
%   PipelineQC/Figures/
%       Figure1_PairedRaw_QC.png/pdf
%       Figure2_SubjectCentered_QC.png/pdf
%       Figure3_BlandAltman_QC.png/pdf
%       Figure4_PercentChange_QC.png/pdf
%       Figure5_OutlierOverview_QC.png/pdf
%
%   PipelineQC/Results/Maps/
%       optional tSNR maps per subject/run/pipeline
%
% Metrics computed per subject-session/run/pipeline:
%   tSNR_med:
%       Median temporal signal-to-noise ratio across voxels.
%       tSNR voxel = mean(signal over time) / SD(signal over time).
%
%   DVARS_mean:
%       Mean root-mean-square signal change between successive volumes.
%       DVARS(t) = sqrt(mean((Y_t - Y_{t-1})^2 across voxels)).
%
%   DVARS_std_mean:
%       DVARS normalized by the median voxelwise temporal SD.
%       This reduces sensitivity to arbitrary intensity scaling.
%
%   GS_percent_sd:
%       100 * SD(global signal) / mean(global signal).
%       A scale-normalized index of global signal fluctuation.
%
%   GSchange_DVARS_corr:
%       Correlation between abs(diff(global signal)) and DVARS.
%       This asks whether DVARS is dominated by global signal shifts.
%
%   FD_median / FD_mean / FD_p95:
%       Framewise displacement from SPM rp*.txt files where available.
%       Rotations are converted to mm using a 50 mm head radius.
%
%   FD_DVARS_corr:
%       Correlation between FD and DVARS. Each pipeline uses the FD of its own
%       rp file (Optcom shares the Tedana realignment). A pipeline without an
%       rp file gets NaN.
%
% Outlier testing:
%   Outliers are flagged using both:
%       1. modified z-score based on MAD, threshold |z| > 3.5
%       2. IQR rule, outside [Q1 - 1.5*IQR, Q3 + 1.5*IQR]
%   The script DOES NOT exclude subjects automatically.
%
% Participant normalization for figures:
%   Subject-centered values are computed by subtracting each participant's
%   mean across sessions/runs/pipelines for that metric. This removes stable
%   between-participant differences and highlights within-participant pipeline
%   effects.

%% ===================== USER SETTINGS ==================================
baseRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain';

% Output layout
qcRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC';
resultsDir = fullfile(qcRoot, 'Results', 'RunQC');
figDir     = fullfile(qcRoot, 'Figures', 'RunQC');
mapDir     = fullfile(resultsDir, 'Maps');

runNames = {'Run1','Run2'};

% Folder names inside each run folder.
% REDO Nov 2026: the classic images are now in RunN itself (no ClassicPreproc
% subfolder). An empty name makes fullfile(runDir,'') = runDir.
classicFolderName = '';
tedanaFolderName  = 'tedana';

% SimpleSum / classic files. This intentionally handles SPM 3D series.
% REDO Nov 2026: s8TCPBNC* (NC session, _01) and s8STCPBFA* (FA session, _02).
% 'S?' means the S may be there or not, so one pattern finds both.
classic3DRegex = '^s8S?TC.*\.nii$';
classic4DFile  = '';  % put a filename here only if you later create one 4D classic file

% Tedana denoised file. This intentionally targets denoised BOLD only.
tedanaDenoisedRegex = '^TEDs8TEDwuTED.*desc-denoised_bold\.nii$';
% Optcom (optimally combined, NOT denoised): third arm, same s8 grid.
tedanaOptcomRegex   = '^TEDs8TEDwuTED.*desc-optcom_bold\.nii$';

% Motion file pattern. SPM realignment params usually rp*.txt.
rpRegex = '^rp.*\.txt$';
% REDO Nov 2026: RunN now holds two motion files and rpmultiple_regressors.txt.
%   classic (SimpleSum): rp_acomb*.txt  -> any rp_ file that does not start with rp_TED
%   Optcom / Tedana:     rp_TEDa*_e1_*.txt (echo 1)
rpRegexClassic = '^rp_(?!TED).*\.txt$';
rpRegexTedana  = '^rp_TEDa.*_e1_.*\.txt$';

% Optional explicit mask. If empty:
%   - if SimpleSum and Tedana dimensions match, a common implicit mask is used
%   - otherwise, each pipeline uses its own implicit mask
maskFile = '';

% SPM path
spmPath = '/Users/sysadmin/Documents/MATLAB/spm12';

% Optional subject-session filter. Leave empty to process all PB_*_* folders.
% Example: sessionFilter = 2 processes PB_*_02 only.
sessionFilter = [];  % [] or 1 or 2

% Optional explicit exclusions. These are NOT for outlier testing; use only
% if you have a prior, documented reason to exclude before QC.
excludeSubjectSessions = {};  % e.g. {'PB_001_02'}

% Save tSNR maps to PipelineQC/Results/Maps
writeTSNRMaps = true;

% If RunLevel_QC_metrics.csv already exists, skip expensive image loading
% and continue with statistics/figures from the saved table.
%
% IMPORTANT: reuse only re-runs the fast stats on a previously computed
% table. If you have changed anything inside the per-run loop or
% compute_qc_metrics (e.g. the DVARS computation), a reused table will be
% STALE and you will silently get old numbers. For that reason reuse now
% also checks a code-version stamp (METRIC_CODE_VERSION below) stored in the
% table, and refuses to reuse a table written by a different version.
% Default is false so a fresh run always recomputes.
% REDO Nov 2026: false, so the table is computed from the new images.
reuseExistingRunTable = false;

% Bump this whenever the per-run metric computation changes. A saved table
% carries this value; reuse is allowed only if it matches.
METRIC_CODE_VERSION = 'qc_v4_3arm_optcom_2026';

% REDO Nov 2026: sessions computed at the same time.
% 2: with the images held in single precision (see load_4D_spm), one run of 510
% volumes needs about 3.6 GB for its three series plus about 2.5 GB while the
% metrics are computed, so about 6 GB per worker. Two workers = about 12 GB of
% the 16 GB. Three would not fit. Set 0 to run one session at a time.
nWorkers = 2;

% Outlier threshold
modifiedZThreshold = 3.5;

% Figure resolution
figDPI = 300;

% Font size
baseFontSize = 11;
%% ======================================================================

%% --- Make output folders ----------------------------------------------
if ~exist(resultsDir,'dir'), mkdir(resultsDir); end
if ~exist(figDir,'dir'), mkdir(figDir); end
if writeTSNRMaps && ~exist(mapDir,'dir'), mkdir(mapDir); end

OUT_RUN_CSV       = fullfile(resultsDir, 'RunLevel_QC_metrics.csv');
OUT_RUN_MAT       = fullfile(resultsDir, 'RunLevel_QC_metrics.mat');
OUT_PAIR_CSV      = fullfile(resultsDir, 'PairedStats_QC_metrics.csv');
OUT_PAIR_PID_CSV  = fullfile(resultsDir, 'PairedStats_QC_metrics_byParticipant.csv');
OUT_RUN_PID_CSV   = fullfile(resultsDir, 'RunLevel_QC_metrics_byParticipant.csv');
OUT_VAR_CSV       = fullfile(resultsDir, 'VarianceTests_QC_metrics.csv');
OUT_OUTLIER_CSV   = fullfile(resultsDir, 'OutlierFlags_QC_metrics.csv');
OUT_EXCLUDE_CSV   = fullfile(resultsDir, 'ExclusionCandidates_QC_metrics.csv');
OUT_LOG_TXT       = fullfile(resultsDir, 'QC_RunLog.txt');

%% --- Initialise SPM ----------------------------------------------------
if ~isempty(spmPath) && exist(spmPath,'dir')
    addpath(spmPath);
end
spm('defaults','fmri');

%% --- Load existing run-level table or compute metrics ------------------
% Default to recompute. Reuse only when the saved table exists AND its metric
% code version matches. (The mismatch and read-error branches below leave this
% false, so a version bump now correctly forces recomputation.)
canReuse = false;
if reuseExistingRunTable && isfile(OUT_RUN_CSV)
    try
        Ttest = readtable(OUT_RUN_CSV);
        if ismember('metric_code_version', Ttest.Properties.VariableNames) ...
                && all(strcmp(string(Ttest.metric_code_version), METRIC_CODE_VERSION))
            canReuse = true;
        else
            fprintf(2, ['\n*** NOT reusing %s: it was written by a different metric code version ' ...
                '(expected "%s"). Recomputing from images. ***\n'], OUT_RUN_CSV, METRIC_CODE_VERSION);
        end
    catch
        fprintf(2, '\n*** Could not read existing table %s; recomputing from images. ***\n', OUT_RUN_CSV);
    end
end

if canReuse
    fprintf('\nReusing existing run-level table (version matched); skipping image extraction:\n  %s\n', OUT_RUN_CSV);
    Tmet = readtable(OUT_RUN_CSV);
    problemRows = [];
else
    if reuseExistingRunTable
        fprintf('\nComputing run-level metrics from images (no reusable table found).\n');
    else
        fprintf('\nComputing run-level metrics from images (reuse disabled).\n');
    end

%% --- Discover subjects -------------------------------------------------
dS = dir(fullfile(baseRoot,'PB_*_*'));
dS = dS([dS.isdir]);
subjects = {dS.name};

if isempty(subjects)
    error('No PB_*_* folders found under %s', baseRoot);
end

% Apply explicit exclusions if requested
if ~isempty(excludeSubjectSessions)
    subjects = setdiff(subjects, excludeSubjectSessions, 'stable');
end

fprintf('Found %d PB_*_* folders under %s\n', numel(subjects), baseRoot);
fidLog = fopen(OUT_LOG_TXT, 'w');
logmsg(fidLog, 'QC run started: %s', datestr(now));
logmsg(fidLog, 'Base root: %s', baseRoot);
logmsg(fidLog, 'Results: %s', resultsDir);
logmsg(fidLog, 'Figures: %s', figDir);

%% ===================== MAIN LOOP (parallel over sessions) =============
% REDO Nov 2026: each session (both runs) is one job. The loop body is unchanged;
% it now lives in the local function qc_one_session at the end of this file.
cfg = struct();
cfg.baseRoot = baseRoot;
cfg.runNames = runNames;
cfg.classicFolderName = classicFolderName;
cfg.tedanaFolderName = tedanaFolderName;
cfg.classic3DRegex = classic3DRegex;
cfg.classic4DFile = classic4DFile;
cfg.tedanaDenoisedRegex = tedanaDenoisedRegex;
cfg.tedanaOptcomRegex = tedanaOptcomRegex;
cfg.rpRegexClassic = rpRegexClassic;
cfg.rpRegexTedana = rpRegexTedana;
cfg.maskFile = maskFile;
cfg.sessionFilter = sessionFilter;
cfg.METRIC_CODE_VERSION = METRIC_CODE_VERSION;
cfg.writeTSNRMaps = writeTSNRMaps;
cfg.mapDir = mapDir;
cfg.resultsDir = resultsDir;
cfg.spmPath = spmPath;
logDir = fullfile(resultsDir, 'logs');
if ~exist(logDir,'dir'), mkdir(logDir); end
cfg.logDir = logDir;

if nWorkers > 0
    pool = gcp('nocreate');
    if ~isempty(pool) && pool.NumWorkers ~= nWorkers, delete(pool); pool = []; end
    if isempty(pool), parpool(nWorkers); end
end
metCell  = cell(numel(subjects), 1);
probCell = cell(numel(subjects), 1);
parfor (sIdx = 1:numel(subjects), nWorkers)
    [metCell{sIdx}, probCell{sIdx}] = qc_one_session(subjects{sIdx}, cfg);
end
metrics     = vertcat(metCell{:});
problemRows = vertcat(probCell{:});
logmsg(fidLog, 'Per-session logs: %s', logDir);

if fclose(fidLog) ~= 0
    warning('Could not close log file cleanly.');
end

if isempty(metrics)
    error('No valid subject/run combinations processed. Check folder names and file patterns.');
end

%% ====================== EXPORT RUN TABLE ==============================
Tmet = struct2table(metrics);
writetable(Tmet, OUT_RUN_CSV);
save(OUT_RUN_MAT, 'metrics', 'Tmet');
fprintf('\nSaved run-level tables:\n  %s\n  %s\n', OUT_RUN_CSV, OUT_RUN_MAT);

if ~isempty(problemRows)
    Tprob = struct2table(problemRows);
    writetable(Tprob, fullfile(resultsDir, 'ProblemRuns_QC.csv'));
end

end  % reuseExistingRunTable branch

%% ====================== DERIVED METRICS ===============================
% Raw vectors
metricsForPairs = define_metric_pairs();          % total-contrast defs (outliers/figures)
metricContrasts = define_metric_contrasts();      % 3-way: combination/denoising/total

Tpair = paired_stats_table_3way(Tmet, metricContrasts);
writetable(Tpair, OUT_PAIR_CSV);
fprintf('\nSaved paired statistics (3-way: combination/denoising/total):\n  %s\n', OUT_PAIR_CSV);

% --- Participant-level inference (runs nested in participants) -------------
% The run-level tests above treat every run as an independent observation, but
% the 138 runs are nested within participants (pid). Aggregating each metric to
% one value per participant (mean across that participant's runs) and rerunning
% the identical 3-way paired tests gives df = n_participants - 1 and respects
% the clustering. Effect sizes and directions are unchanged; this is the
% inferential unit to report. Run-level spaghetti plots remain valid for display.
Tpid = aggregate_to_participant(Tmet, metricContrasts);
writetable(Tpid, OUT_RUN_PID_CSV);
Tpair_pid = paired_stats_table_3way(Tpid, metricContrasts);
writetable(Tpair_pid, OUT_PAIR_PID_CSV);
fprintf('\nSaved participant-level paired statistics (n = %d participants, df = %d):\n  %s\n', ...
    height(Tpid), height(Tpid) - 1, OUT_PAIR_PID_CSV);
report_participant_level(Tpair_pid);

Tvar = variance_tests_table_3way(Tmet, metricContrasts);
writetable(Tvar, OUT_VAR_CSV);
fprintf('\nSaved variance tests (3-way):\n  %s\n', OUT_VAR_CSV);

Tout = outlier_flags_table(Tmet, metricsForPairs, modifiedZThreshold);
writetable(Tout, OUT_OUTLIER_CSV);
fprintf('\nSaved outlier flags:\n  %s\n', OUT_OUTLIER_CSV);

Texcl = exclusion_candidates_table(Tout, Tmet);
writetable(Texcl, OUT_EXCLUDE_CSV);
fprintf('\nSaved exclusion candidates:\n  %s\n', OUT_EXCLUDE_CSV);

% Add subject-centered values for figures and save an augmented table.
Taug = add_subject_centered_columns(Tmet, metricsForPairs);
writetable(Taug, fullfile(resultsDir, 'RunLevel_QC_metrics_with_subject_centering.csv'));

%% ====================== PUBLICATION FIGURES ===========================
set(groot, 'defaultAxesFontSize', baseFontSize);
set(groot, 'defaultTextFontSize', baseFontSize);

make_figure_paired_raw(Tmet, figDir, figDPI);
make_figure_subject_centered(Taug, figDir, figDPI);
make_figure_bland_altman(Tmet, figDir, figDPI);
make_figure_percent_change(Tmet, figDir, figDPI);
make_figure_outlier_overview(Tout, Tmet, figDir, figDPI);

fprintf('\nDone. Outputs saved to:\n  Results: %s\n  Figures: %s\n', resultsDir, figDir);
end

%% ======================================================================
%% Metric definitions
%% ======================================================================
function pairs = define_metric_pairs()
% Build as a cell array first, then concatenate. This avoids MATLAB's
% 'Subscripted assignment between dissimilar structures' error in some
% versions when using pairs(end+1) on an empty struct.
pairsCell = {
    metric_pair('tSNR_med', 'tSNR_SS_med', 'tSNR_Ted_med', 'Median tSNR', 'higher')
    metric_pair('DVARS_mean', 'DVARS_SS_m', 'DVARS_Ted_m', 'Mean DVARS', 'lower')
    metric_pair('DVARSstd_mean', 'DVARSstd_SS_m', 'DVARSstd_Ted_m', 'Standardized mean DVARS', 'lower')
    metric_pair('GS_percent_sd', 'GS_percent_sd_SS', 'GS_percent_sd_Ted', 'Global signal SD (%)', 'lower')
    metric_pair('GSchange_DVARS_corr', 'GSchange_DVARS_corr_SS', 'GSchange_DVARS_corr_Ted', 'Corr(|ΔGS|, DVARS)', 'lower')
    metric_pair('FD_DVARS_corr', 'FD_DVARS_corr_SS', 'FD_DVARS_corr_Ted', 'Corr(FD, DVARS)', 'lower')
    metric_pair('FD_median', 'FD_med_SS', 'FD_med_Ted', 'Median FD (mm)', 'same')
};
pairs = [pairsCell{:}];
end

function p = metric_pair(name, colSS, colTed, label, desiredDirection)
p = struct('name', name, 'colSS', colSS, 'colTed', colTed, 'label', label, 'desiredDirection', desiredDirection);
end

%% ======================================================================
%% Tables
%% ======================================================================
function C = define_metric_contrasts()
% Three-arm decomposition: each base metric yields three contrasts.
%   combination = Optcom - SimpleSum, denoising = Tedana - Optcom,
%   total = Tedana - SimpleSum. colLo/colHi name the run-table columns.
base = {
    'tSNR_med',           'tSNR_SS_med',            'tSNR_Opt_med',            'tSNR_Ted_med',            'Median tSNR',              'higher'
    'DVARS_mean',         'DVARS_SS_m',             'DVARS_Opt_m',             'DVARS_Ted_m',             'Mean DVARS',               'lower'
    'DVARSstd_mean',      'DVARSstd_SS_m',          'DVARSstd_Opt_m',          'DVARSstd_Ted_m',          'Standardized mean DVARS',  'lower'
    'GS_percent_sd',      'GS_percent_sd_SS',       'GS_percent_sd_Opt',       'GS_percent_sd_Ted',       'Global signal SD (%)',     'lower'
    'GSchange_DVARS_corr','GSchange_DVARS_corr_SS', 'GSchange_DVARS_corr_Opt', 'GSchange_DVARS_corr_Ted', 'Corr(|dGS|, DVARS)',       'lower'
    'FD_DVARS_corr',      'FD_DVARS_corr_SS',       'FD_DVARS_corr_Opt',       'FD_DVARS_corr_Ted',       'Corr(FD, DVARS)',          'lower'
    'FD_median',          'FD_med_SS',              'FD_med_Opt',              'FD_med_Ted',              'Median FD (mm)',           'same'
    };
% contrast name, lo column index in base, hi column index in base
cdef = {'combination',2,3; 'denoising',3,4; 'total',2,4};
C = struct('name',{},'contrast',{},'colLo',{},'colHi',{},'label',{},'direction',{});
for i = 1:size(base,1)
    for c = 1:size(cdef,1)
        C(end+1) = struct('name',base{i,1}, 'contrast',cdef{c,1}, ...
            'colLo',base{i,cdef{c,2}}, 'colHi',base{i,cdef{c,3}}, ...
            'label',base{i,5}, 'direction',base{i,6}); %#ok<AGROW>
    end
end
end

function T = paired_stats_table_3way(Tmet, C)
% Paired stats for each metric x contrast (hi - lo).
rows = [];
vn = Tmet.Properties.VariableNames;
for i = 1:numel(C)
    if ~ismember(C(i).colLo, vn) || ~ismember(C(i).colHi, vn), continue; end
    A = Tmet.(C(i).colLo); B = Tmet.(C(i).colHi);
    ok = isfinite(A) & isfinite(B); A = A(ok); B = B(ok); D = B - A;
    row = struct();
    row.metric = string(C(i).name); row.contrast = string(C(i).contrast);
    row.label = string(C(i).label); row.direction = string(C(i).direction);
    row.n_pairs = numel(D);
    row.mean_lo = nanmean_local(A); row.mean_hi = nanmean_local(B);
    row.median_lo = nanmedian_local(A); row.median_hi = nanmedian_local(B);
    row.mean_diff_hi_minus_lo = nanmean_local(D);
    row.median_diff_hi_minus_lo = nanmedian_local(D);
    if numel(D) >= 3
        try
            [~, pval, ~, st] = ttest(B, A);
            row.t = st.tstat; row.df = st.df; row.p_ttest = pval;
        catch
            row.t = NaN; row.df = NaN; row.p_ttest = NaN;
        end
        try, row.p_signrank = signrank(B, A); catch, row.p_signrank = NaN; end
        sdD = nanstd_local(D);
        if sdD > 0, row.cohens_dz = nanmean_local(D) / sdD; else, row.cohens_dz = NaN; end
    else
        row.t = NaN; row.df = NaN; row.p_ttest = NaN; row.p_signrank = NaN; row.cohens_dz = NaN;
    end
    rows = [rows; row]; %#ok<AGROW>
end
T = struct2table(rows);
end

function Tpid = aggregate_to_participant(Tmet, C)
% Collapse the run-level table to one row per participant (pid), averaging each
% metric column across that participant's runs. Original metric column names are
% preserved so paired_stats_table_3way can be reused unchanged. Participant is
% the pid field (PB_###), which is shared across sessions and runs, so both
% sessions of a person fall in one cluster.
vn = Tmet.Properties.VariableNames;
metricCols = unique([{C.colLo}, {C.colHi}], 'stable');
metricCols = metricCols(ismember(metricCols, vn));
pids = unique(Tmet.pid);
Tpid = table();
Tpid.pid = pids;
Tpid.n_runs = zeros(numel(pids), 1);
for k = 1:numel(pids)
    Tpid.n_runs(k) = sum(Tmet.pid == pids(k));
end
for j = 1:numel(metricCols)
    col = metricCols{j};
    v = nan(numel(pids), 1);
    for k = 1:numel(pids)
        vals = Tmet.(col)(Tmet.pid == pids(k));
        vals = vals(isfinite(vals));
        if ~isempty(vals), v(k) = mean(vals); end
    end
    Tpid.(col) = v;
end
end

function report_participant_level(Tpair_pid)
% Console summary of the participant-level tSNR and DVARS decomposition.
want = {'tSNR_med', 'DVARS_mean'};
fprintf('\nParticipant-level QC decomposition (paired t across participants):\n');
for i = 1:height(Tpair_pid)
    if ismember(char(Tpair_pid.metric(i)), want)
        fprintf('  %-11s %-11s  mean %8.2f -> %8.2f   t(%d) = %6.2f   p = %.2e   d_z = %5.2f\n', ...
            char(Tpair_pid.metric(i)), char(Tpair_pid.contrast(i)), ...
            Tpair_pid.mean_lo(i), Tpair_pid.mean_hi(i), Tpair_pid.df(i), ...
            Tpair_pid.t(i), Tpair_pid.p_ttest(i), Tpair_pid.cohens_dz(i));
    end
end
end

function T = variance_tests_table_3way(Tmet, C)
% Variance ratio + F-test for each metric x contrast.
rows = [];
vn = Tmet.Properties.VariableNames;
for i = 1:numel(C)
    if ~ismember(C(i).colLo, vn) || ~ismember(C(i).colHi, vn), continue; end
    A = Tmet.(C(i).colLo); B = Tmet.(C(i).colHi);
    ok = isfinite(A) & isfinite(B); A = A(ok); B = B(ok);
    row = struct();
    row.metric = string(C(i).name); row.contrast = string(C(i).contrast);
    row.var_lo = nanvar_local(A); row.var_hi = nanvar_local(B);
    row.var_ratio_lo_over_hi = row.var_lo / (row.var_hi + eps);
    try
        [hF, pF] = vartest2(A, B);
    catch
        hF = NaN; pF = NaN;
    end
    row.h_vartest2 = hF; row.p_vartest2 = pF;
    rows = [rows; row]; %#ok<AGROW>
end
T = struct2table(rows);
end

function T = paired_stats_table(Tmet, pairs)
rows = struct([]);
for i = 1:numel(pairs)
    p = pairs(i);
    if ~ismember(p.colSS, Tmet.Properties.VariableNames) || ~ismember(p.colTed, Tmet.Properties.VariableNames)
        continue;
    end
    A = Tmet.(p.colSS);
    B = Tmet.(p.colTed);
    idx = isfinite(A) & isfinite(B);
    A = A(idx); B = B(idx);
    D = B - A;
    n = numel(D);

    row = struct();
    row.metric = p.name;
    row.label = p.label;
    row.n_pairs = n;
    row.mean_SS = nanmean_local(A);
    row.mean_Ted = nanmean_local(B);
    row.median_SS = nanmedian_local(A);
    row.median_Ted = nanmedian_local(B);
    row.mean_diff_Ted_minus_SS = nanmean_local(D);
    row.median_diff_Ted_minus_SS = nanmedian_local(D);
    row.percent_change_mean = 100 * nanmean_local(D) / (nanmean_local(A) + eps);
    row.cohens_dz = nanmean_local(D) / (nanstd_local(D) + eps);

    if n >= 2
        try
            [~, pval, ~, st] = ttest(B, A);
            row.t = st.tstat;
            row.df = st.df;
            row.p_ttest = pval;
        catch
            row.t = NaN; row.df = NaN; row.p_ttest = NaN;
        end
        try
            row.p_signrank = signrank(B, A);
        catch
            row.p_signrank = NaN;
        end
    else
        row.t = NaN; row.df = NaN; row.p_ttest = NaN; row.p_signrank = NaN;
    end
    rows = [rows; row]; %#ok<AGROW>
end
T = struct2table(rows);
end

function T = variance_tests_table(Tmet, pairs)
rows = struct([]);
for i = 1:numel(pairs)
    p = pairs(i);
    A = Tmet.(p.colSS);
    B = Tmet.(p.colTed);
    idx = isfinite(A) & isfinite(B);
    A = A(idx); B = B(idx);
    n = numel(A);

    row = struct();
    row.metric = p.name;
    row.label = p.label;
    row.n_pairs = n;
    row.var_SS = nanvar_local(A);
    row.var_Ted = nanvar_local(B);
    row.var_ratio_SS_over_Ted = row.var_SS / (row.var_Ted + eps);

    if n >= 3
        try
            [hF, pF] = vartest2(A, B);
        catch
            hF = NaN; pF = NaN;
        end
        try
            x = [A(:); B(:)];
            g = [repmat({'SimpleSum'}, numel(A), 1); repmat({'Tedana'}, numel(B), 1)];
            pL = vartestn(x, g, 'TestType','LeveneAbsolute', 'Display','off');
        catch
            pL = NaN;
        end
    else
        hF = NaN; pF = NaN; pL = NaN;
    end
    row.h_vartest2 = hF;
    row.p_vartest2 = pF;
    row.p_levene = pL;
    rows = [rows; row]; %#ok<AGROW>
end
T = struct2table(rows);
end

function Tout = outlier_flags_table(Tmet, pairs, modifiedZThreshold)
rows = struct([]);
for i = 1:numel(pairs)
    p = pairs(i);
    for pipe = 1:2
        if pipe == 1
            col = p.colSS; pipeline = 'SimpleSum';
        else
            col = p.colTed; pipeline = 'Tedana';
        end
        x = Tmet.(col);
        mz = modified_z(x);
        q1 = prctile(x(isfinite(x)), 25);
        q3 = prctile(x(isfinite(x)), 75);
        iqrVal = q3 - q1;
        low = q1 - 1.5 * iqrVal;
        high = q3 + 1.5 * iqrVal;
        for r = 1:height(Tmet)
            row = struct();
            row.subj = Tmet.subj{r};
            row.pid = Tmet.pid(r);
            row.session = Tmet.session(r);
            row.run = Tmet.run{r};
            row.pipeline = pipeline;
            row.metric = p.name;
            row.value = x(r);
            row.modified_z = mz(r);
            row.outlier_modified_z = isfinite(mz(r)) && abs(mz(r)) > modifiedZThreshold;
            row.iqr_low = low;
            row.iqr_high = high;
            row.outlier_iqr = isfinite(x(r)) && (x(r) < low || x(r) > high);
            rows = [rows; row]; %#ok<AGROW>
        end
    end
end
Tout = struct2table(rows);
end

function Texcl = exclusion_candidates_table(Tout, Tmet)
% Summarize outlier burden by subject-session/run.
keys = strcat(Tout.subj, '_', Tout.run);
[ukeys, ~, ic] = unique(keys);
rows = struct([]);
for k = 1:numel(ukeys)
    idx = ic == k;
    subj = Tout.subj{find(idx,1)};
    run  = Tout.run{find(idx,1)};
    row = struct();
    row.subj = subj;
    row.pid = Tout.pid(find(idx,1));
    row.session = Tout.session(find(idx,1));
    row.run = run;
    row.n_outlier_modified_z = sum(Tout.outlier_modified_z(idx));
    row.n_outlier_iqr = sum(Tout.outlier_iqr(idx));
    row.any_outlier = row.n_outlier_modified_z > 0 || row.n_outlier_iqr > 0;

    rmet = strcmp(Tmet.subj, subj) & strcmp(Tmet.run, run);
    if any(rmet)
        row.FD_median_SS = Tmet.FD_med_SS(find(rmet,1));
        row.FD_p95_SS = Tmet.FD_p95_SS(find(rmet,1));
        row.FD_median_Ted = Tmet.FD_med_Ted(find(rmet,1));
        row.FD_p95_Ted = Tmet.FD_p95_Ted(find(rmet,1));
    else
        row.FD_median_SS = NaN; row.FD_p95_SS = NaN;
        row.FD_median_Ted = NaN; row.FD_p95_Ted = NaN;
    end
    rows = [rows; row]; %#ok<AGROW>
end
Texcl = struct2table(rows);
Texcl = sortrows(Texcl, {'any_outlier','n_outlier_modified_z','n_outlier_iqr'}, {'descend','descend','descend'});
end

function Taug = add_subject_centered_columns(Tmet, pairs)
Taug = Tmet;
vn = Tmet.Properties.VariableNames;
for i = 1:numel(pairs)
    p = pairs(i);
    % derive the optcom column name from the SimpleSum one (handles both the
    % '..._SS_...' middle form and the trailing '..._SS' form)
    optCol = strrep(p.colSS, '_SS_', '_Opt_');
    if strcmp(optCol, p.colSS)
        optCol = regexprep(p.colSS, '_SS$', '_Opt');
    end
    hasOpt = ismember(optCol, vn);

    if hasOpt
        vals = [Tmet.(p.colSS); Tmet.(optCol); Tmet.(p.colTed)];
    else
        vals = [Tmet.(p.colSS); Tmet.(p.colTed)];
    end
    muAll = mean(vals, 'omitnan');
    sdAll = std(vals,  'omitnan');
    Taug.([p.colSS '_zPooled'])  = (Tmet.(p.colSS)  - muAll) ./ (sdAll + eps);
    Taug.([p.colTed '_zPooled']) = (Tmet.(p.colTed) - muAll) ./ (sdAll + eps);
    if hasOpt
        Taug.([optCol '_zPooled']) = (Tmet.(optCol) - muAll) ./ (sdAll + eps);
    end

    cenSS = NaN(height(Tmet),1);
    cenTed = NaN(height(Tmet),1);
    cenOpt = NaN(height(Tmet),1);
    pids = unique(Tmet.pid);
    for j = 1:numel(pids)
        idx = Tmet.pid == pids(j);
        if hasOpt
            subjVals = [Tmet.(p.colSS)(idx); Tmet.(optCol)(idx); Tmet.(p.colTed)(idx)];
        else
            subjVals = [Tmet.(p.colSS)(idx); Tmet.(p.colTed)(idx)];
        end
        subjMean = mean(subjVals, 'omitnan');
        cenSS(idx) = Tmet.(p.colSS)(idx) - subjMean;
        cenTed(idx) = Tmet.(p.colTed)(idx) - subjMean;
        if hasOpt
            cenOpt(idx) = Tmet.(optCol)(idx) - subjMean;
        end
    end
    Taug.([p.colSS '_subjectCentered']) = cenSS;
    Taug.([p.colTed '_subjectCentered']) = cenTed;
    if hasOpt
        Taug.([optCol '_subjectCentered']) = cenOpt;
    end
end
end

%% ======================================================================
%% Figures
%% ======================================================================
function make_figure_paired_raw(Tmet, figDir, dpi)
h = figure('Color','w','Name','Figure1 Paired Raw QC','Position',[100 100 1400 950]);
tiledlayout(2,2,'Padding','compact','TileSpacing','compact');

nexttile;
plot_three_with_box(Tmet.tSNR_SS_med, Tmet.tSNR_Opt_med, Tmet.tSNR_Ted_med, 'Median tSNR', 'A. Temporal SNR');

nexttile;
plot_three_with_box(Tmet.DVARSstd_SS_m, Tmet.DVARSstd_Opt_m, Tmet.DVARSstd_Ted_m, 'Standardized mean DVARS', 'B. Standardized DVARS');

nexttile;
plot_three_with_box(Tmet.GS_percent_sd_SS, Tmet.GS_percent_sd_Opt, Tmet.GS_percent_sd_Ted, 'Global signal SD (%)', 'C. Global signal fluctuation');

nexttile;
plot_three_with_box(Tmet.FD_DVARS_corr_SS, Tmet.FD_DVARS_corr_Opt, Tmet.FD_DVARS_corr_Ted, 'Corr(FD, DVARS)', 'D. Motion coupling', [-1 1]);

sgtitle(sprintf('Run-level QC: SimpleSum vs Optcom vs Tedana (n=%d runs)', height(Tmet)), 'FontWeight','bold');
save_figure(h, figDir, 'Figure1_PairedRaw_QC', dpi);
end

function make_figure_subject_centered(Taug, figDir, dpi)
h = figure('Color','w','Name','Figure2 Subject Centered QC','Position',[100 100 1400 950]);
tiledlayout(2,2,'Padding','compact','TileSpacing','compact');

nexttile;
plot_three_with_box(Taug.tSNR_SS_med_subjectCentered, Taug.tSNR_Opt_med_subjectCentered, Taug.tSNR_Ted_med_subjectCentered, 'Subject-centered median tSNR', 'A. tSNR');

nexttile;
plot_three_with_box(Taug.DVARSstd_SS_m_subjectCentered, Taug.DVARSstd_Opt_m_subjectCentered, Taug.DVARSstd_Ted_m_subjectCentered, 'Subject-centered standardized DVARS', 'B. DVARS');

nexttile;
plot_three_with_box(Taug.GS_percent_sd_SS_subjectCentered, Taug.GS_percent_sd_Opt_subjectCentered, Taug.GS_percent_sd_Ted_subjectCentered, 'Subject-centered GS SD (%)', 'C. Global signal fluctuation');

nexttile;
plot_three_with_box(Taug.GSchange_DVARS_corr_SS_subjectCentered, Taug.GSchange_DVARS_corr_Opt_subjectCentered, Taug.GSchange_DVARS_corr_Ted_subjectCentered, 'Subject-centered Corr(|dGS|, DVARS)', 'D. Global-change coupling');

sgtitle('Participant-normalized QC differences', 'FontWeight','bold');
save_figure(h, figDir, 'Figure2_SubjectCentered_QC', dpi);
end

function make_figure_bland_altman(Tmet, figDir, dpi)
h = figure('Color','w','Name','Figure3 Bland Altman QC','Position',[100 100 1300 520]);
tiledlayout(1,2,'Padding','compact','TileSpacing','compact');

nexttile;
plot_bland_altman(Tmet.tSNR_SS_med, Tmet.tSNR_Ted_med, 'Median tSNR');

nexttile;
plot_bland_altman(Tmet.DVARSstd_SS_m, Tmet.DVARSstd_Ted_m, 'Standardized mean DVARS');

sgtitle('Bland-Altman agreement: Tedana minus SimpleSum', 'FontWeight','bold');
save_figure(h, figDir, 'Figure3_BlandAltman_QC', dpi);
end

function make_figure_percent_change(Tmet, figDir, dpi)
h = figure('Color','w','Name','Figure4 Percent Change QC','Position',[100 100 1300 520]);
tiledlayout(1,2,'Padding','compact','TileSpacing','compact');

nexttile;
plot_percent_change(Tmet.tSNR_SS_med, Tmet.tSNR_Ted_med, 'Median tSNR');

nexttile;
plot_percent_change(Tmet.DVARSstd_SS_m, Tmet.DVARSstd_Ted_m, 'Standardized mean DVARS');

sgtitle('Percent change: Tedana relative to SimpleSum', 'FontWeight','bold');
save_figure(h, figDir, 'Figure4_PercentChange_QC', dpi);
end

function make_figure_outlier_overview(Tout, Tmet, figDir, dpi)
% Number of outlier flags per run.
keys = strcat(Tout.subj, '_', Tout.run);
[ukeys, ~, ic] = unique(keys, 'stable');
countsMAD = zeros(numel(ukeys),1);
countsIQR = zeros(numel(ukeys),1);
for i = 1:numel(ukeys)
    idx = ic == i;
    countsMAD(i) = sum(Tout.outlier_modified_z(idx));
    countsIQR(i) = sum(Tout.outlier_iqr(idx));
end

h = figure('Color','w','Name','Figure5 Outlier Overview','Position',[100 100 1300 520]);
tiledlayout(1,2,'Padding','compact','TileSpacing','compact');

nexttile;
bar([countsMAD countsIQR]);
legend({'MAD modified z','IQR'}, 'Location','northwest');
ylabel('Number of metric flags');
title('A. Outlier flags per subject-run');
set(gca,'XTick',1:numel(ukeys),'XTickLabel',ukeys,'XTickLabelRotation',90);
grid on;

nexttile;
plot_paired_with_box(Tmet.FD_p95_SS, Tmet.FD_p95_Ted, '95th percentile FD (mm)', 'B. Motion summary');

sgtitle('Outlier and motion diagnostics', 'FontWeight','bold');
save_figure(h, figDir, 'Figure5_OutlierOverview_QC', dpi);
end

function plot_paired_with_box(A, B, ylab, ttl, ylims)
if nargin < 5, ylims = []; end
idx = isfinite(A) & isfinite(B);
A = A(idx); B = B(idx);
n = numel(A);

if n < 2
    axis off;
    text(0.05,0.55,'Panel skipped','FontSize',14,'FontWeight','bold');
    text(0.05,0.40,'Reason: not enough paired data','FontSize',12);
    return;
end

hold on;
for i = 1:n
    plot([1 2], [A(i) B(i)], '-', 'Color', [0.65 0.65 0.65], 'LineWidth', 0.8);
end

x = [A(:); B(:)];
g = [ones(n,1); 2*ones(n,1)];
boxplot(x, g, 'Labels', {'SimpleSum','Tedana'}, 'Whisker', 1.5, 'Symbol', '', 'Widths', 0.45);

rng(1, 'twister');
jit = 0.09;
scatter(1 + (rand(n,1)-0.5)*2*jit, A, 18, 'filled', 'MarkerFaceAlpha', 0.55);
scatter(2 + (rand(n,1)-0.5)*2*jit, B, 18, 'filled', 'MarkerFaceAlpha', 0.55);
plot(1, mean(A,'omitnan'), 'kd', 'MarkerSize', 7, 'LineWidth', 1.4);
plot(2, mean(B,'omitnan'), 'kd', 'MarkerSize', 7, 'LineWidth', 1.4);

ylabel(ylab);
title(sprintf('%s (n=%d)', ttl, n));
grid on;
if ~isempty(ylims), ylim(ylims); end
hold off;
end

function plot_three_with_box(A, O, B, ylab, ttl, ylims)
% Three-arm analogue of plot_paired_with_box: SimpleSum, Optcom, Tedana, with
% per-run lines connecting all three so the combination step (SimpleSum to
% Optcom) and the denoising step (Optcom to Tedana) are both visible.
if nargin < 6, ylims = []; end
idx = isfinite(A) & isfinite(O) & isfinite(B);
A = A(idx); O = O(idx); B = B(idx);
n = numel(A);

if n < 2
    axis off;
    text(0.05,0.55,'Panel skipped','FontSize',14,'FontWeight','bold');
    text(0.05,0.40,'Reason: not enough paired data','FontSize',12);
    return;
end

hold on;
for i = 1:n
    plot([1 2 3], [A(i) O(i) B(i)], '-', 'Color', [0.65 0.65 0.65], 'LineWidth', 0.8);
end

x = [A(:); O(:); B(:)];
g = [ones(n,1); 2*ones(n,1); 3*ones(n,1)];
boxplot(x, g, 'Labels', {'SimpleSum','Optcom','Tedana'}, 'Whisker', 1.5, 'Symbol', '', 'Widths', 0.5);

rng(1, 'twister');
jit = 0.09;
scatter(1 + (rand(n,1)-0.5)*2*jit, A, 18, 'filled', 'MarkerFaceAlpha', 0.55);
scatter(2 + (rand(n,1)-0.5)*2*jit, O, 18, 'filled', 'MarkerFaceAlpha', 0.55);
scatter(3 + (rand(n,1)-0.5)*2*jit, B, 18, 'filled', 'MarkerFaceAlpha', 0.55);
plot(1, mean(A,'omitnan'), 'kd', 'MarkerSize', 7, 'LineWidth', 1.4);
plot(2, mean(O,'omitnan'), 'kd', 'MarkerSize', 7, 'LineWidth', 1.4);
plot(3, mean(B,'omitnan'), 'kd', 'MarkerSize', 7, 'LineWidth', 1.4);

ylabel(ylab);
title(sprintf('%s (n=%d)', ttl, n));
grid on;
if ~isempty(ylims), ylim(ylims); end
hold off;
end

function plot_bland_altman(A, B, labelText)
idx = isfinite(A) & isfinite(B);
A = A(idx); B = B(idx);
M = (A + B) ./ 2;
D = B - A;
md = mean(D, 'omitnan');
sd = std(D, 'omitnan');
scatter(M, D, 28, 'filled', 'MarkerFaceAlpha', 0.7); hold on;
yline(md, 'LineWidth', 1.4);
yline(md + 1.96*sd, '--', 'LineWidth', 1.0);
yline(md - 1.96*sd, '--', 'LineWidth', 1.0);
yline(0, ':', 'LineWidth', 0.8);
xlabel(sprintf('Mean %s across pipelines', labelText));
ylabel(sprintf('Tedana - SimpleSum %s', labelText));
title(labelText);
grid on; hold off;
end

function plot_percent_change(A, B, labelText)
idx = isfinite(A) & isfinite(B) & A ~= 0;
pct = 100 * (B(idx) - A(idx)) ./ A(idx);
histogram(pct, 18);
xline(0, '--', 'LineWidth', 1.0);
xline(mean(pct,'omitnan'), 'LineWidth', 1.4);
xlabel(sprintf('%% change in %s', labelText));
ylabel('Number of runs');
title(sprintf('%s; mean = %.1f%%', labelText, mean(pct,'omitnan')));
grid on;
end

function save_figure(h, figDir, stem, dpi)
png = fullfile(figDir, [stem '.png']);
pdf = fullfile(figDir, [stem '.pdf']);
try
    exportgraphics(h, png, 'Resolution', dpi, 'BackgroundColor','white');
    exportgraphics(h, pdf, 'ContentType','vector', 'BackgroundColor','white');
catch
    print(h, png, '-dpng', sprintf('-r%d', dpi));
    print(h, pdf, '-dpdf', '-bestfit');
end
fprintf('Saved figure:\n  %s\n  %s\n', png, pdf);
end

%% ======================================================================
%% Loading, masking, metrics
%% ======================================================================
function f = find_first_matching_file(folder, regexPattern)
f = '';
if ~isfolder(folder), return; end
d = dir(folder);
for i = 1:numel(d)
    if d(i).isdir, continue; end
    if ~isempty(regexp(d(i).name, regexPattern, 'once'))
        f = fullfile(folder, d(i).name);
        return;
    end
end
end

function fspec = fspec_to_cell_or_char(filesA)
% spm_select returns a char matrix for 3D series. spm_vol accepts it.
fspec = filesA;
end

function [Y, V] = load_4D_spm(fspec)
% REDO Nov 2026: the series is read volume by volume into a SINGLE precision
% array (4 bytes per value, about 7 significant digits) and not double (8 bytes).
% This halves the memory, which is what allows two workers on 16 GB.
% compute_qc_metrics still converts the in-mask data to double before it
% computes mean, SD and tSNR. Results can differ from the double version from
% about the 6th significant digit on.
V = spm_vol(fspec);
Y = zeros([V(1).dim(1:3) numel(V)], 'single');
for t = 1:numel(V)
    Y(:,:,:,t) = single(spm_read_vols(V(t)));
end
end

function [maskA, maskB, maskMode] = make_qc_masks(maskFile, YA, YB)
% DEPRECATED. Retained for reference only. The main loop no longer calls
% this; it resamples both pipelines to a shared grid and intersects the
% implicit masks instead, so that metrics are computed over identical voxels.
if ~isempty(maskFile)
    Vm = spm_vol(maskFile);
    Mm = spm_read_vols(Vm);
    M = Mm > 0;
    if isequal(size(M), size(YA,1:3)) && isequal(size(M), size(YB,1:3))
        maskA = M; maskB = M; maskMode = 'external_common';
    elseif isequal(size(M), size(YA,1:3))
        maskA = M; maskB = implicit_mask(YB); maskMode = 'external_A_pipeline_B';
    elseif isequal(size(M), size(YB,1:3))
        maskA = implicit_mask(YA); maskB = M; maskMode = 'pipeline_A_external_B';
    else
        maskA = implicit_mask(YA); maskB = implicit_mask(YB); maskMode = 'pipeline_specific_external_mismatch';
    end
else
    if isequal(size(YA,1:3), size(YB,1:3))
        maskA0 = implicit_mask(YA);
        maskB0 = implicit_mask(YB);
        common = maskA0 & maskB0;
        maskA = common; maskB = common; maskMode = 'common_implicit';
    else
        maskA = implicit_mask(YA);
        maskB = implicit_mask(YB);
        maskMode = 'pipeline_specific_implicit';
    end
end
end

function Yout = resample_series_to_ref(Vsrc, Vref, Ysrc) %#ok<INUSD>
% Resample a 4D source series onto the reference voxel grid Vref using
% trilinear interpolation through the two affines. Vsrc is the source vol
% struct array (one element per volume, as returned by spm_vol on a 4D
% file). Ysrc is accepted for interface symmetry but not required, because
% sampling is done from disk-backed Vsrc via spm_sample_vol.
%
% Voxels falling outside the source field of view return 0 and are removed
% later by the implicit mask intersection.
if isempty(Vsrc) || ~isfield(Vsrc(1),'mat') || ~isfield(Vref,'mat')
    error('resample_series_to_ref: missing volume geometry (mat) on source or reference.');
end
if abs(det(Vref.mat)) < eps || abs(det(Vsrc(1).mat)) < eps
    error('resample_series_to_ref: singular affine matrix; cannot resample.');
end
dimRef = Vref.dim(1:3);
[xi, yi, zi] = ndgrid(1:dimRef(1), 1:dimRef(2), 1:dimRef(3));
xyz1 = [xi(:)'; yi(:)'; zi(:)'; ones(1, numel(xi))];
world = Vref.mat * xyz1;          % reference voxels -> world (mm)
nT = numel(Vsrc);
Yout = zeros([dimRef nT]);
hold = 1;                          % trilinear
for t = 1:nT
    voxSrc = Vsrc(t).mat \ world;  % world -> source voxel coordinates
    vals = spm_sample_vol(Vsrc(t), voxSrc(1,:), voxSrc(2,:), voxSrc(3,:), hold);
    if numel(vals) ~= prod(dimRef)
        error('resample_series_to_ref: sampled %d values, expected %d at volume %d.', ...
            numel(vals), prod(dimRef), t);
    end
    Yout(:,:,:,t) = reshape(vals, dimRef);
end
if ~any(isfinite(Yout(:)) & Yout(:) ~= 0)
    error('resample_series_to_ref: resampled series is all zero/NaN; likely affine or FOV mismatch.');
end
end

function Yscaled = grand_mean_scale(Y, mask, target)
% Scale a 4D series so its in-mask grand mean equals target. Makes raw
% DVARS comparable across pipelines on different native intensity scales.
sz = size(Y);
Y2 = reshape(Y, [], sz(4));
inmask = Y2(mask(:), :);
gm = mean(inmask(isfinite(inmask)));
if ~isfinite(gm) || gm == 0
    Yscaled = Y;
    return;
end
Yscaled = Y .* (target / gm);
end

function mask = implicit_mask(Y)
% Conservative implicit mask: finite, nonzero first-volume signal, and nonzero temporal SD.
Y1 = Y(:,:,:,1);
mask = isfinite(Y1) & Y1 ~= 0;
if size(Y,4) > 1
    sd = std(Y, 0, 4);
    mask = mask & isfinite(sd) & sd > 0;
end
end

function [met, tSNR] = compute_qc_metrics(Y, mask)
sz = size(Y);
nT = sz(4);
if nnz(mask) < 10
    error('compute_qc_metrics: shared mask has only %d voxels; comparison not meaningful.', nnz(mask));
end
Y2 = reshape(Y, [], nT);
idx = find(mask(:));
data = double(Y2(idx, :));

mu = mean(data, 2, 'omitnan');
sd = std(data, 0, 2, 'omitnan');
tSNRvec = mu ./ (sd + eps);
tSNRvec(~isfinite(tSNRvec)) = NaN;

tSNR = zeros(sz(1:3));
tSNR(mask) = tSNRvec;

if nT > 1
    diffData = diff(data, 1, 2);
    DVARS = sqrt(mean(diffData.^2, 1, 'omitnan'))';

    % Standardized DVARS.
    % The scale must be estimated from the temporal-DIFFERENCE series, not
    % the signal SD, and only from voxels that actually carry variance.
    % After ME-ICA a large fraction of in-mask voxels are driven to near-zero
    % temporal variance; taking the median voxel SD over all masked voxels
    % then lands on those dead voxels, collapses the denominator and makes
    % standardized DVARS explode (values in the thousands for denoised data).
    % We therefore estimate the per-voxel SD of the difference series and take
    % the median over the upper half of nonzero voxels, which is robust to the
    % near-flat voxel population.
    sdDiff = std(diffData, 0, 2, 'omitnan');         % per-voxel SD of temporal differences
    goodD  = isfinite(sdDiff) & sdDiff > 0;
    if any(goodD)
        thrD     = median(sdDiff(goodD), 'omitnan');
        coreVox  = sdDiff(goodD & sdDiff >= thrD);
        diffScale = median(coreVox, 'omitnan');
    else
        diffScale = NaN;
    end
    if ~isfinite(diffScale) || diffScale == 0
        DVARSstd = nan(size(DVARS));
    else
        DVARSstd = DVARS ./ diffScale;
    end
else
    DVARS = NaN;
    DVARSstd = NaN;
end

GS = mean(data, 1, 'omitnan')';
GS_percent_sd = 100 * std(GS, 'omitnan') / (mean(GS, 'omitnan') + eps);

if numel(GS) > 1 && numel(DVARS) > 1
    dGS = abs(diff(GS));
    T = min(numel(dGS), numel(DVARS));
    GSchange_DVARS_corr = corr(dGS(1:T), DVARS(1:T), 'rows','complete');
    GSraw_DVARS_corr = corr(GS(2:(T+1)), DVARS(1:T), 'rows','complete');
else
    GSchange_DVARS_corr = NaN;
    GSraw_DVARS_corr = NaN;
end

met = struct();
met.nVox = numel(idx);
met.tSNR_med = median(tSNRvec, 'omitnan');
met.tSNR_mean = mean(tSNRvec, 'omitnan');
met.tSNR_iqr = prctile(tSNRvec,75) - prctile(tSNRvec,25);
met.DVARS = DVARS;
met.DVARS_mean = mean(DVARS, 'omitnan');
met.DVARS_median = median(DVARS, 'omitnan');
met.DVARS_p95 = prctile(DVARS,95);
met.DVARS_std_mean = mean(DVARSstd, 'omitnan');
met.GS = GS;
met.GS_percent_sd = GS_percent_sd;
met.GSchange_DVARS_corr = GSchange_DVARS_corr;
met.GSraw_DVARS_corr = GSraw_DVARS_corr;
end

function save_tSNR_map(Vref, tSNR, outname)
Vout = Vref;
Vout.fname = outname;
Vout.descrip = 'tSNR map';
spm_write_vol(Vout, tSNR);
end

function FD = compute_FD(rpFile)
rp = load(rpFile);
if size(rp,2) < 6
    error('rp file %s has fewer than 6 columns.', rpFile);
end
% If this is a nuisance file with more than 6 columns, use the last 6
% (the motion columns come last in the nuisance files).
rp = rp(:, end-5:end);
R = 50; % mm head radius
trans = rp(:,1:3);
rot   = rp(:,4:6); % radians
dtrans = abs(diff(trans,1,1));
drot   = abs(diff(rot,1,1)) * R;
FD = sum(dtrans,2) + sum(drot,2);
end

%% ======================================================================
%% Small utilities
%% ======================================================================
function mz = modified_z(x)
x = double(x);
med = median(x, 'omitnan');
madVal = median(abs(x - med), 'omitnan');
if madVal == 0 || isnan(madVal)
    mz = NaN(size(x));
else
    mz = 0.6745 * (x - med) ./ madVal;
end
end

function rows = add_problem(rows, subj, pid, sess, runName, problem, detail)
row = struct();
row.subj = subj;
row.pid = pid;
row.session = sess;
row.run = runName;
row.problem = problem;
row.detail = detail;
rows = [rows; row]; %#ok<AGROW>
fprintf('Problem: %s %s | %s | %s\n', subj, runName, problem, detail);
end

function s = first_file_string(fspec)
if ischar(fspec)
    if size(fspec,1) > 1
        s = strtrim(fspec(1,:));
    else
        s = fspec;
    end
elseif iscell(fspec)
    s = fspec{1};
else
    s = '';
end
end

function logmsg(fid, fmt, varargin)
msg = sprintf(fmt, varargin{:});
fprintf('%s\n', msg);
if fid > 0
    fprintf(fid, '%s\n', msg);
end
end

function y = nanmean_local(x)
y = mean(x, 'omitnan');
end

function y = nanmedian_local(x)
y = median(x, 'omitnan');
end

function y = nanstd_local(x)
y = std(x, 'omitnan');
end

function y = nanvar_local(x)
y = var(x, 'omitnan');
end

function [metrics, problemRows] = qc_one_session(subj, cfg)
% One session (PB_xxx_0x): the body of the former main loop, unchanged.
% It runs on a parallel worker, so SPM is put on the path here, and the log
% lines of this session go to their own file in Results/RunQC/logs.
baseRoot = cfg.baseRoot;
runNames = cfg.runNames;
classicFolderName = cfg.classicFolderName;
tedanaFolderName = cfg.tedanaFolderName;
classic3DRegex = cfg.classic3DRegex;
classic4DFile = cfg.classic4DFile;
tedanaDenoisedRegex = cfg.tedanaDenoisedRegex;
tedanaOptcomRegex = cfg.tedanaOptcomRegex;
rpRegexClassic = cfg.rpRegexClassic;
rpRegexTedana = cfg.rpRegexTedana;
maskFile = cfg.maskFile;
sessionFilter = cfg.sessionFilter;
METRIC_CODE_VERSION = cfg.METRIC_CODE_VERSION;
writeTSNRMaps = cfg.writeTSNRMaps;
mapDir = cfg.mapDir;
resultsDir = cfg.resultsDir;
spmPath = cfg.spmPath;
addpath(fullfile(spmPath,'config')); addpath(fullfile(spmPath,'matlabbatch')); addpath(spmPath);
spm('defaults','fmri');
metrics = [];
problemRows = [];
fidLog = fopen(fullfile(cfg.logDir, ['QC_RunLog_' subj '.txt']), 'w');
for onePass = 1:1   % one pass only: keeps the 'continue' statements of the body valid
    subjDir = fullfile(baseRoot, subj);

    tokens = regexp(subj, 'PB_(\d+)_([0-9]+)', 'tokens', 'once');
    if isempty(tokens)
        logmsg(fidLog, 'Skipping %s: name does not match PB_###_##.', subj);
        continue;
    end

    pid  = str2double(tokens{1});
    sess = str2double(tokens{2});

    if ~isempty(sessionFilter) && ~ismember(sess, sessionFilter)
        continue;
    end

    fprintf('\n=============================\nSubject-session: %s\n=============================\n', subj);
    logmsg(fidLog, 'Subject-session: %s', subj);

    for r = 1:numel(runNames)
        runName = runNames{r};
        runDir  = fullfile(subjDir, runName);

        simplesumRunDir = fullfile(runDir, classicFolderName);
        tedanaDir       = fullfile(runDir, tedanaFolderName);

        if ~isfolder(runDir)
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_run_folder', runDir);
            continue;
        end
        if ~isfolder(simplesumRunDir)
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_simplesum_folder', simplesumRunDir);
            continue;
        end
        if ~isfolder(tedanaDir)
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_tedana_folder', tedanaDir);
            continue;
        end

        % ----------- SimpleSum files -----------
        if ~isempty(classic4DFile)
            fA = fullfile(simplesumRunDir, classic4DFile);
            if ~isfile(fA)
                problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_simplesum_4D', fA);
                continue;
            end
            filesA = fA;
        else
            filesA = spm_select('FPList', simplesumRunDir, classic3DRegex);
            if isempty(filesA)
                problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_simplesum_3D_series', simplesumRunDir);
                continue;
            end
        end

        % ----------- Tedana denoised file -----------
        fB = find_first_matching_file(tedanaDir, tedanaDenoisedRegex);
        if isempty(fB)
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_tedana_denoised', tedanaDir);
            continue;
        end

        if endsWith(fB, '.gz')
            logmsg(fidLog, 'Decompressing %s', fB);
            gunzip(fB);
            fB = fB(1:end-3);
        end

        % ----------- Optcom file (third arm) -----------
        fO = find_first_matching_file(tedanaDir, tedanaOptcomRegex);
        if isempty(fO)
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'missing_tedana_optcom', tedanaDir);
            continue;
        end
        if endsWith(fO, '.gz')
            gunzip(fO);
            fO = fO(1:end-3);
        end

        % ----------- Load data -----------
        try
            [YA, VA] = load_4D_spm(fspec_to_cell_or_char(filesA));
            [YB, VB] = load_4D_spm(fB);
            [YO, VO] = load_4D_spm(fO);
        catch ME
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'load_error', ME.message);
            continue;
        end

        if ndims(YA) < 4 || ndims(YB) < 4 || ndims(YO) < 4
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'loaded_data_not_4D', '');
            continue;
        end

        % Align number of volumes if needed.
        nTA = size(YA,4);
        nTB = size(YB,4);
        nTO = size(YO,4);
        nT  = min([nTA, nTB, nTO]);
        if ~isequal(nTA, nTB, nTO)
            logmsg(fidLog, 'Time mismatch %s %s: SimpleSum=%d Optcom=%d Tedana=%d. Cropping all to %d.', subj, runName, nTA, nTO, nTB, nT);
            YA = YA(:,:,:,1:nT);
            YB = YB(:,:,:,1:nT);
            YO = YO(:,:,:,1:nT);
        end

        dimsMatch = isequal(size(YA,1:3), size(YB,1:3));
        if ~dimsMatch
            logmsg(fidLog, 'Spatial dims differ %s %s: SimpleSum=%s Tedana=%s. Resampling to a shared grid.', ...
                subj, runName, mat2str(size(YA,1:3)), mat2str(size(YB,1:3)));
        end

        % ----------- Bring both pipelines into a common voxel grid --------
        % The two pipelines are written on different grids (SimpleSum is the
        % larger normalized series; Tedana denoised is a separate, smaller
        % grid), so their implicit masks cover different voxel populations.
        % Computing tSNR / DVARS / global-signal within those pipeline-
        % specific masks compares different brain coverage and inflates the
        % apparent tSNR gain and global-signal reduction. We therefore
        % resample SimpleSum into the Tedana grid (the smaller/tighter grid,
        % chosen to bound memory and to limit comparison to shared coverage)
        % and compute every metric inside a single shared mask.
        if ~dimsMatch || ~isequal(VA(1).mat, VB(1).mat)
            try
                YA = resample_series_to_ref(VA, VB(1), YA);
            catch ME
                problemRows = add_problem(problemRows, subj, pid, sess, runName, 'resample_error', ME.message);
                continue;
            end
            refV = VB(1);  % SimpleSum now lives on the Tedana grid
        else
            refV = VA(1);
        end

        % Optcom is normally already on the Tedana grid; resample only if not.
        if ~isequal(size(YO,1:3), refV.dim) || ~isequal(VO(1).mat, refV.mat)
            try
                YO = resample_series_to_ref(VO, refV, YO);
            catch ME
                problemRows = add_problem(problemRows, subj, pid, sess, runName, 'resample_error_optcom', ME.message);
                continue;
            end
        end

        % ----------- Shared mask -----------
        % Always intersect the two co-registered implicit masks. maskFile, if
        % provided, must match the reference (Tedana) grid.
        if ~isempty(maskFile)
            Vm = spm_vol(maskFile);
            if isequal(Vm.dim, refV.dim) && isequal(Vm.mat, refV.mat)
                Mm = spm_read_vols(Vm) > 0;
                commonMask = Mm & implicit_mask(YA) & implicit_mask(YB);
                maskMode = 'external_on_ref_grid_intersected';
            else
                commonMask = implicit_mask(YA) & implicit_mask(YB);
                maskMode = 'external_grid_mismatch_fell_back_to_common_implicit';
                logmsg(fidLog, 'Mask file grid does not match reference grid for %s %s; using common implicit mask.', subj, runName);
            end
        else
            commonMask = implicit_mask(YA) & implicit_mask(YB);
            maskMode = 'common_implicit_shared_grid';
        end
        commonMask = commonMask & implicit_mask(YO);
        maskA = commonMask; maskB = commonMask; maskO = commonMask;

        % ----------- Grand-mean intensity scaling -----------
        % Raw DVARS and any raw coupling magnitude are scale dependent, and
        % the two pipelines are on different intensity scales (optimal
        % combination and component removal change the scaling). Scale each
        % series to a common in-mask grand mean of 1000 so that raw DVARS is
        % comparable across pipelines. tSNR and GS_percent_sd are already
        % scale invariant and are unaffected by this step.
        YA = grand_mean_scale(YA, commonMask, 1000);
        YB = grand_mean_scale(YB, commonMask, 1000);
        YO = grand_mean_scale(YO, commonMask, 1000);

        % ----------- Metrics -----------
        try
            [metA, tSNR_A] = compute_qc_metrics(YA, maskA);
            [metB, tSNR_B] = compute_qc_metrics(YB, maskB);
            [metO, tSNR_O] = compute_qc_metrics(YO, maskO);
        catch ME
            problemRows = add_problem(problemRows, subj, pid, sess, runName, 'metric_error', ME.message);
            continue;
        end

        % ----------- Motion files -----------
        rpA = find_first_matching_file(runDir, rpRegexClassic);
        rpB = find_first_matching_file(runDir, rpRegexTedana);

        FD_A = []; FD_B = [];
        FD_A_forCoupling = []; FD_B_forCoupling = [];
        FD_med_A = NaN; FD_mean_A = NaN; FD_p95_A = NaN;
        FD_med_B = NaN; FD_mean_B = NaN; FD_p95_B = NaN;
        FD_DVARS_corr_A = NaN; FD_DVARS_corr_B = NaN;

        if ~isempty(rpA)
            try
                FD_A = compute_FD(rpA);
                FD_med_A  = median(FD_A, 'omitnan');
                FD_mean_A = mean(FD_A, 'omitnan');
                FD_p95_A  = prctile(FD_A, 95);
                FD_A_forCoupling = FD_A;
            catch ME
                logmsg(fidLog, 'Could not compute FD SimpleSum for %s %s: %s', subj, runName, ME.message);
            end
        end

        if ~isempty(rpB)
            try
                FD_B = compute_FD(rpB);
                FD_med_B  = median(FD_B, 'omitnan');
                FD_mean_B = mean(FD_B, 'omitnan');
                FD_p95_B  = prctile(FD_B, 95);
                FD_B_forCoupling = FD_B;
            catch ME
                logmsg(fidLog, 'Could not compute FD Tedana for %s %s: %s', subj, runName, ME.message);
            end
        end

        % Coupling metric: each pipeline must use its OWN FD. The previous
        % rule of reusing SimpleSum FD for Tedana when the Tedana rp file was
        % missing made FD_DVARS_corr_SS and _Ted share the same FD vector,
        % which biased the between-pipeline coupling comparison. If a
        % pipeline has no FD, its coupling stays NaN and drops from the paired
        % test (n_pairs reflects this).

        if ~isempty(FD_A_forCoupling)
            T = min(numel(FD_A_forCoupling), numel(metA.DVARS));
            if T > 3
                FD_DVARS_corr_A = corr(FD_A_forCoupling(1:T), metA.DVARS(1:T), 'rows','complete');
            end
        end

        if ~isempty(FD_B_forCoupling)
            T = min(numel(FD_B_forCoupling), numel(metB.DVARS));
            if T > 3
                FD_DVARS_corr_B = corr(FD_B_forCoupling(1:T), metB.DVARS(1:T), 'rows','complete');
            end
        end

        % Optcom uses the SAME realignment as Tedana (one set of echoes), so
        % its FD equals FD_B; only its DVARS differs.
        FD_DVARS_corr_O = NaN;
        if ~isempty(FD_B_forCoupling)
            T = min(numel(FD_B_forCoupling), numel(metO.DVARS));
            if T > 3
                FD_DVARS_corr_O = corr(FD_B_forCoupling(1:T), metO.DVARS(1:T), 'rows','complete');
            end
        end

        % ----------- Collect one row per subject/run -----------
        m = struct();
        m.subj              = subj;
        m.pid               = pid;
        m.session           = sess;
        m.run               = runName;
        m.metric_code_version = METRIC_CODE_VERSION;
        m.nVolumes          = nT;
        m.nVox_SS           = metA.nVox;
        m.nVox_Ted          = metB.nVox;
        m.maskMode          = maskMode;
        m.simplesum_file    = first_file_string(filesA);
        m.tedana_file       = fB;

        m.tSNR_SS_med       = metA.tSNR_med;
        m.tSNR_Ted_med      = metB.tSNR_med;
        m.tSNR_SS_mean      = metA.tSNR_mean;
        m.tSNR_Ted_mean     = metB.tSNR_mean;
        m.tSNR_SS_iqr       = metA.tSNR_iqr;
        m.tSNR_Ted_iqr      = metB.tSNR_iqr;

        m.DVARS_SS_m        = metA.DVARS_mean;
        m.DVARS_Ted_m       = metB.DVARS_mean;
        m.DVARS_SS_med      = metA.DVARS_median;
        m.DVARS_Ted_med     = metB.DVARS_median;
        m.DVARS_SS_p95      = metA.DVARS_p95;
        m.DVARS_Ted_p95     = metB.DVARS_p95;
        m.DVARSstd_SS_m     = metA.DVARS_std_mean;
        m.DVARSstd_Ted_m    = metB.DVARS_std_mean;

        m.GS_percent_sd_SS  = metA.GS_percent_sd;
        m.GS_percent_sd_Ted = metB.GS_percent_sd;
        m.GSchange_DVARS_corr_SS  = metA.GSchange_DVARS_corr;
        m.GSchange_DVARS_corr_Ted = metB.GSchange_DVARS_corr;
        m.GSraw_DVARS_corr_SS     = metA.GSraw_DVARS_corr;
        m.GSraw_DVARS_corr_Ted    = metB.GSraw_DVARS_corr;

        m.hasFD_SS          = ~isempty(FD_A_forCoupling);
        m.hasFD_Ted         = ~isempty(FD_B_forCoupling);
        m.FD_DVARS_corr_SS  = FD_DVARS_corr_A;
        m.FD_DVARS_corr_Ted = FD_DVARS_corr_B;
        m.FD_med_SS         = FD_med_A;
        m.FD_med_Ted        = FD_med_B;
        m.FD_mean_SS        = FD_mean_A;
        m.FD_mean_Ted       = FD_mean_B;
        m.FD_p95_SS         = FD_p95_A;
        m.FD_p95_Ted        = FD_p95_B;
        m.rpSS_path         = rpA;
        m.rpTed_path        = rpB;

        % ----------- Optcom (third arm) columns -----------
        m.nVox_Opt          = metO.nVox;
        m.tSNR_Opt_med      = metO.tSNR_med;
        m.tSNR_Opt_mean     = metO.tSNR_mean;
        m.tSNR_Opt_iqr      = metO.tSNR_iqr;
        m.DVARS_Opt_m       = metO.DVARS_mean;
        m.DVARS_Opt_med     = metO.DVARS_median;
        m.DVARS_Opt_p95     = metO.DVARS_p95;
        m.DVARSstd_Opt_m    = metO.DVARS_std_mean;
        m.GS_percent_sd_Opt = metO.GS_percent_sd;
        m.GSchange_DVARS_corr_Opt = metO.GSchange_DVARS_corr;
        m.GSraw_DVARS_corr_Opt    = metO.GSraw_DVARS_corr;
        m.FD_DVARS_corr_Opt = FD_DVARS_corr_O;
        m.FD_med_Opt        = FD_med_B;   % optcom shares tedana realignment
        m.FD_mean_Opt       = FD_mean_B;
        m.FD_p95_Opt        = FD_p95_B;

        metrics = [metrics; m]; %#ok<AGROW>

        % ----------- Save tSNR maps to centralized QC folder -----------
        if writeTSNRMaps
            try
                outA = fullfile(mapDir, sprintf('tSNR_SimpleSum_%s_%s.nii', subj, runName));
                save_tSNR_map(refV, tSNR_A, outA);
            catch ME
                logmsg(fidLog, 'Failed writing SimpleSum tSNR for %s %s: %s', subj, runName, ME.message);
            end
            try
                outB = fullfile(mapDir, sprintf('tSNR_Tedana_%s_%s.nii', subj, runName));
                save_tSNR_map(refV, tSNR_B, outB);
            catch ME
                logmsg(fidLog, 'Failed writing Tedana tSNR for %s %s: %s', subj, runName, ME.message);
            end
            try
                outO = fullfile(mapDir, sprintf('tSNR_Optcom_%s_%s.nii', subj, runName));
                save_tSNR_map(refV, tSNR_O, outO);
            catch ME
                logmsg(fidLog, 'Failed writing Optcom tSNR for %s %s: %s', subj, runName, ME.message);
            end
        end

        fprintf('OK: %s %s\n', subj, runName);
    end
end
if fidLog > 0, fclose(fidLog); end
end
