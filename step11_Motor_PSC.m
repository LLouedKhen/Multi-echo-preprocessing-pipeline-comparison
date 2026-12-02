function PB_motor_taskPSC_3way()
% PB_motor_taskPSC_3way (3-arm: SimpleSum, Optcom, Tedana)
%
% Scale-invariant amplitude comparison of the Motor response across the three
% arms, as percent signal change (PSC). Replaces the raw first-level beta in
% the ROI ANOVA and removes the sum-versus-average units mismatch between
% SimpleSum and the combined arms.
%
% PSC = 100 * SF * con / baseline, per voxel, where
%   con      = first-level contrast (con_0002.nii),
%   baseline = mean of the session-constant betas (SPM.xX.iB columns),
%   SF       = HRF-peak scaling; fixed by the design, identical across arms,
%              so it cancels in every between-arm F/t/d_z/p. Left at 1 (PSC
%              reads as % of session baseline). No global/grand-mean scaling
%              is assumed; con and baseline share units, so con/baseline is
%              dimensionless fractional signal change and is valid across BOTH
%              the combination and the denoising step (PSC does not divide by
%              the residual, so ICA variance removal does not bias it).
%
% Group stats: one-way RM-ANOVA per ROI (arm as within factor), Holm across
% ROIs; paired steps (combination/denoising/total) with paired t, Wilcoxon,
% d_z, Holm within ROI; one-sample t vs 0 per arm. Consumes existing
% con_0001.nii, beta_*.nii, SPM.mat. Does not rerun GLMs.

%% ===================== USER SETTINGS =====================
brainRoot = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain';
outRoot   = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC/Results/MotorPSC';   % csv files
figRoot   = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC/Figures/MotorPSC';   % figures
if ~exist(outRoot, 'dir'), mkdir(outRoot); end
if ~exist(figRoot, 'dir'), mkdir(figRoot); end

spmPath = '/Users/sysadmin/Documents/MATLAB/spm12';   % '' if already on path
if ~isempty(spmPath) && exist(spmPath, 'dir'), addpath(spmPath); end
spm('defaults', 'fmri');

subjectGlob = 'PB_*_02';
% PB_021_02 is additionally excluded: it is absent from the Button press
% second-level model (n=33), so including it here would put the PSC sample
% out of step with the whole-brain sample.
excludeSubjects = {'PB_015_02', 'PB_024_02', 'PB_021_02', 'PB_001_02'};

contrastIndex = 2;                          % con_0002 = Motor (button press)
conName = sprintf('con_%04d.nii', contrastIndex);

SF = 1;                                      % HRF-peak scaling; cancels cross-arm
minBaselineAbs = 1e-6;                       % divide-by-~0 guard

pipes = struct('name',{},'firstFolder',{});
pipes(end+1) = struct('name','SimpleSum','firstFolder','ResultsPBFA_ModelSanity');
pipes(end+1) = struct('name','Optcom',   'firstFolder','ResultsPBFA_ModelSanityOptcom');
pipes(end+1) = struct('name','Tedana',   'firstFolder','ResultsPBFA_ModelSanityTed');

contrasts = struct('label',{},'hi',{},'lo',{});
contrasts(end+1) = struct('label','combination','hi','Optcom','lo','SimpleSum');
contrasts(end+1) = struct('label','denoising',  'hi','Tedana','lo','Optcom');
contrasts(end+1) = struct('label','total',      'hi','Tedana','lo','SimpleSum');

roiRadiusMM = 8;
roi = struct('name', {}, 'xyz', {});
roi(end+1) = struct('name','L_M1',      'xyz',[-38 -22 56]);   % M1 (Hardwick et al. 2018)
roi(end+1) = struct('name','R_M1',      'xyz',[40 -18 60]);   % M1 (Hardwick et al. 2018)
roi(end+1) = struct('name','SMA',       'xyz',[-2 0 54]);
roi(end+1) = struct('name','L_Putamen', 'xyz',[-26 -6 0]);   % Hardwick et al. 2018
roi(end+1) = struct('name','R_Putamen', 'xyz',[24 -4 8]);   % Hardwick et al. 2018
roi(end+1) = struct('name','L_Thalamus','xyz',[-14 -20 6]);   % Hardwick et al. 2018
roi(end+1) = struct('name','R_Thalamus','xyz',[14 -18 6]);   % Hardwick et al. 2018
roi(end+1) = struct('name','L_Cerebellum','xyz',[-24 -54 -24]); % cerebellar lobule VI (Hardwick et al. 2018)
roi(end+1) = struct('name','R_Cerebellum','xyz',[20 -54 -24]); % cerebellar lobule VI (Hardwick et al. 2018)

plotOrder = {'L_M1','R_M1','SMA','L_Putamen','R_Putamen','L_Thalamus','R_Thalamus','L_Cerebellum','R_Cerebellum'};

%% ===================== SUBJECTS =====================
d = dir(fullfile(brainRoot, subjectGlob));
d = d([d.isdir]);
subjectNames = sort(setdiff({d.name}, excludeSubjects, 'stable'));
fprintf('Found %d motor-session subjects.\n', numel(subjectNames));

%% ===================== PER-SUBJECT PSC =====================
pscTable = table();
for s = 1:numel(subjectNames)
    subj = subjectNames{s};
    subjDir = fullfile(brainRoot, subj);

    PSC = struct(); Vref = struct(); haveAll = true;
    for p = 1:numel(pipes)
        fdir = fullfile(subjDir, pipes(p).firstFolder);
        conF = fullfile(fdir, conName);
        if ~isfile(conF)
            fprintf('Skipping %s: missing %s con file.\n', subj, pipes(p).name);
            haveAll = false; break;
        end
        [C, V] = read_vol(conF);
        B = constant_beta_image(fdir);
        if isempty(B)
            fprintf('Skipping %s: could not build %s baseline.\n', subj, pipes(p).name);
            haveAll = false; break;
        end
        B(abs(B) < minBaselineAbs) = NaN;
        PSC.(pipes(p).name)  = 100 * SF * (C ./ B);
        Vref.(pipes(p).name) = V;
    end
    if ~haveAll, continue; end

    for r = 1:numel(roi)
        vals = struct();
        for p = 1:numel(pipes)
            nm = pipes(p).name;
            vals.(nm) = roi_mean(PSC.(nm), Vref.(nm), roi(r).xyz, roiRadiusMM);
        end
        newRow = table( string(subj), string(roi(r).name), ...
            vals.SimpleSum, vals.Optcom, vals.Tedana, ...
            vals.Optcom - vals.SimpleSum, vals.Tedana - vals.Optcom, vals.Tedana - vals.SimpleSum, ...
            'VariableNames', {'subject','roi','PSC_SimpleSum','PSC_Optcom','PSC_Tedana', ...
            'delta_combination','delta_denoising','delta_total'} );
        pscTable = [pscTable; newRow]; %#ok<AGROW>
    end
end
pscCsv = fullfile(outRoot, 'MotorPSC_ROI_perSubject.csv');
writetable(pscTable, pscCsv);
fprintf('Wrote %s\n', pscCsv);

%% ===================== RM-ANOVA (per ROI, Holm across ROIs) =====================
roiNames = unique(pscTable.roi, 'stable');
anovaRows = table();
for r = 1:numel(roiNames)
    T = pscTable(pscTable.roi == roiNames(r), :);
    Y = [T.PSC_SimpleSum, T.PSC_Optcom, T.PSC_Tedana];
    Y = Y(all(isfinite(Y), 2), :);
    if size(Y,1) < 3, continue; end
    [F, df1, df2, pOmni, petaSq] = rm_anova1(Y);
    anovaRows = [anovaRows; table( roiNames(r), size(Y,1), F, df1, df2, pOmni, petaSq, ...
        'VariableNames', {'roi','n','F','df1','df2','p_omnibus','partial_eta_sq'} )]; %#ok<AGROW>
end
[anovaRows.p_omnibus_holm, anovaRows.omnibus_sig_holm] = holm(anovaRows.p_omnibus, 0.05);
writetable(anovaRows, fullfile(outRoot, 'MotorPSC_ROI_RMANOVA.csv'));
fprintf('Wrote MotorPSC_ROI_RMANOVA.csv\n'); disp(anovaRows);

%% ===================== PAIRED STEPS (per ROI, Holm within ROI) =====================
stepRows = table();
for r = 1:numel(roiNames)
    T = pscTable(pscTable.roi == roiNames(r), :);
    pvec = nan(numel(contrasts),1); tmp = cell(numel(contrasts),1);
    for c = 1:numel(contrasts)
        x = T.(['PSC_' contrasts(c).lo]); y = T.(['PSC_' contrasts(c).hi]);
        ok = isfinite(x) & isfinite(y); x = x(ok); y = y(ok); dd = y - x;
        if numel(dd) < 3, continue; end
        [~, ptt, ~, st] = ttest(y, x);
        try, psr = signrank(y, x); catch, psr = NaN; end
        dz  = mean(dd) / std(dd);
        pct = 100 * mean(dd) / mean(x);
        pvec(c) = ptt;
        tmp{c} = table( roiNames(r), string(contrasts(c).label), numel(dd), ...
            mean(x), mean(y), mean(dd), median(dd), pct, st.tstat, ptt, psr, dz, ...
            'VariableNames', {'roi','step','n','mean_lo','mean_hi','mean_delta', ...
            'median_delta','percent_change','paired_t','paired_t_p','signrank_p','cohens_dz'} );
    end
    [pholm, sholm] = holm(pvec, 0.05);
    for c = 1:numel(contrasts)
        if isempty(tmp{c}), continue; end
        tmp{c}.paired_t_p_holm = pholm(c);
        tmp{c}.sig_holm = sholm(c);
        stepRows = [stepRows; tmp{c}]; %#ok<AGROW>
    end
end
writetable(stepRows, fullfile(outRoot, 'MotorPSC_ROI_StepStats.csv'));
fprintf('Wrote MotorPSC_ROI_StepStats.csv\n'); disp(stepRows);

%% ===================== MOTOR RESPONSE PRESENT (one-sample vs 0) =====================
presentRows = table();
for r = 1:numel(roiNames)
    T = pscTable(pscTable.roi == roiNames(r), :);
    for p = 1:numel(pipes)
        v = T.(['PSC_' pipes(p).name]); v = v(isfinite(v));
        if numel(v) < 3, continue; end
        [~, pp, ~, st] = ttest(v, 0);
        presentRows = [presentRows; table( roiNames(r), string(pipes(p).name), numel(v), ...
            mean(v), st.tstat, pp, mean(v)/std(v), ...
            'VariableNames', {'roi','arm','n','mean_PSC','t','p','cohens_d'} )]; %#ok<AGROW>
    end
end
writetable(presentRows, fullfile(outRoot, 'MotorPSC_ROI_ResponsePresent.csv'));
fprintf('Wrote MotorPSC_ROI_ResponsePresent.csv\n');

%% ===================== FIGURES =====================
% Not wrapped in try/catch: a figure failure should surface as a normal
% error. Every CSV is already written by here.
make_psc_pub_figure(pscTable, pipes, plotOrder, anovaRows, stepRows, figRoot);
make_paired_figure(pscTable, pipes, plotOrder, figRoot);
fprintf('Done. Tables in %s\n      Figures in %s\n', outRoot, figRoot);
end

%% =======================================================================
%%                               HELPERS
%% =======================================================================
function [Y, V] = read_vol(f)
V = spm_vol(f); Y = spm_read_vols(V);
end

function B = constant_beta_image(firstDir)
% Session-mean baseline = mean of the constant (block) betas from SPM.xX.iB.
B = [];
spmFile = fullfile(firstDir, 'SPM.mat'); idx = [];
if isfile(spmFile)
    try
        S = load(spmFile, 'SPM');
        if isfield(S,'SPM') && isfield(S.SPM,'xX') && isfield(S.SPM.xX,'iB')
            idx = S.SPM.xX.iB(:)';
        end
    catch, idx = []; end
end
betas = dir(fullfile(firstDir, 'beta_*.nii'));
if isempty(betas), return; end
if isempty(idx)
    warning('No SPM.xX.iB in %s; using the last beta image as baseline.', firstDir);
    idx = numel(betas);
end
acc = []; k = 0;
for i = 1:numel(idx)
    bf = fullfile(firstDir, sprintf('beta_%04d.nii', idx(i)));
    if ~isfile(bf), continue; end
    Yi = spm_read_vols(spm_vol(bf));
    if isempty(acc), acc = zeros(size(Yi)); end
    acc = acc + Yi; k = k + 1;
end
if k == 0, return; end
B = acc / k;
end

function val = roi_mean(vol, V, xyzMNI, radiusMM)
dims = size(vol);
[xg, yg, zg] = ndgrid(1:dims(1), 1:dims(2), 1:dims(3));
vox = [xg(:)'; yg(:)'; zg(:)'; ones(1, numel(xg))];
mni = V.mat * vox;
dist = sqrt(sum((mni(1:3, :) - xyzMNI(:)).^2, 1));
mask = reshape(dist <= radiusMM, dims);
vals = vol(mask); vals = vals(isfinite(vals));
if isempty(vals), val = NaN; else, val = mean(vals); end
end

function [F, df1, df2, p, petaSq] = rm_anova1(Y)
% One-way repeated-measures ANOVA. Y = n subjects x k conditions, complete.
[n, k] = size(Y);
GM = mean(Y(:)); condMeans = mean(Y,1); subjMeans = mean(Y,2);
SS_cond = n * sum((condMeans - GM).^2);
SS_subj = k * sum((subjMeans - GM).^2);
SS_tot  = sum((Y(:) - GM).^2);
SS_err  = SS_tot - SS_cond - SS_subj;
df1 = k - 1; df2 = (k - 1) * (n - 1);
MS_cond = SS_cond/df1; MS_err = SS_err/df2;
F = MS_cond/MS_err;
petaSq = SS_cond / (SS_cond + SS_err);
if exist('fcdf','file'), p = 1 - fcdf(F, df1, df2);
else, p = betainc(df2/(df2 + df1*F), df2/2, df1/2); end
end

function [padj, sig] = holm(p, alpha)
p = p(:); padj = nan(size(p)); sig = false(size(p));
ok = find(isfinite(p)); [ps, order] = sort(p(ok)); m = numel(ps);
adj = zeros(m,1); running = 0;
for i = 1:m
    running = max(running, (m - i + 1) * ps(i));
    adj(i) = min(running, 1);
end
padj(ok(order)) = adj; sig(ok) = padj(ok) < alpha;
end

function s = star_str(p)
if isnan(p),     s = 'n.s.';
elseif p < .001, s = '***';
elseif p < .01,  s = '**';
elseif p < .05,  s = '*';
else,            s = 'n.s.'; end
end

function make_psc_pub_figure(pscTable, pipes, plotOrder, anovaRows, stepRows, outRoot)
present = unique(cellstr(pscTable.roi))';
rois = plotOrder(ismember(plotOrder, present));
nR = numel(rois); nP = numel(pipes); armNames = {pipes.name};
M = nan(nR, nP); SE = nan(nR, nP);
for i = 1:nR
    T = pscTable(pscTable.roi == string(rois{i}), :);
    for p = 1:nP
        v = T.(['PSC_' pipes(p).name]); v = v(isfinite(v));
        M(i,p) = mean(v); SE(i,p) = std(v)/sqrt(numel(v));
    end
end
cols = [0.87 0.16 0.55; 0.13 0.20 0.55; 0.85 0.66 0.10];   % Fig 3: SS/Optcom/Tedana
fig = figure('Color','w','Position',[100 100 980 440], 'Visible','off');
set(fig,'DefaultAxesFontName','Arial','DefaultTextFontName','Arial');
ax = axes(fig); hold(ax,'on');
b = bar(ax, 1:nR, M, 'grouped', 'EdgeColor','none', 'BarWidth',0.9);
for p = 1:nP, b(p).FaceColor = cols(min(p,size(cols,1)),:); end
for p = 1:nP
    errorbar(ax, b(p).XEndPoints, M(:,p), SE(:,p), 'k', 'linestyle','none', ...
        'LineWidth',0.8, 'CapSize',4);
end
yline(ax, 0, 'k-', 'LineWidth',0.5);
yTop = max(M + SE, [], 2); span = max(yTop) - min([0; min(M(:))]);
for i = 1:nR
    xs = arrayfun(@(bb) bb.XEndPoints(i), b);
    aRow = anovaRows(anovaRows.roi == string(rois{i}), :);
    if ~isempty(aRow)
        text(ax, mean(xs), yTop(i) + 0.10*span, star_str(aRow.p_omnibus_holm(1)), ...
            'HorizontalAlignment','center','FontSize',9,'FontWeight','bold');
    end
    draw_step_bracket(ax, xs(1), xs(2), yTop(i)+0.02*span, 0.02*span, step_star(stepRows, rois{i}, 'combination'));
    draw_step_bracket(ax, xs(2), xs(3), yTop(i)+0.045*span, 0.02*span, step_star(stepRows, rois{i}, 'denoising'));
end
set(ax,'XTick',1:nR,'XTickLabel',rois,'TickLabelInterpreter','none','FontSize',9);
xtickangle(ax,30); xlim(ax,[0.4 nR+0.6]);
ylabel(ax,'Motor response (PSC, % of baseline)','FontSize',10);
title(ax,'Motor response amplitude by ROI (PSC)','FontSize',11,'FontWeight','bold');
legend(b, armNames, 'Box','off','Location','northeast','FontSize',9);
ax.Box = 'off'; hold(ax,'off');
exportgraphics(fig, fullfile(outRoot,'MotorPSC_pub.png'), 'Resolution', 300);
try, exportgraphics(fig, fullfile(outRoot,'MotorPSC_pub.pdf'), 'ContentType','vector'); catch, end
close(fig);
end

function txt = step_star(stepRows, roiName, stepName)
row = stepRows(stepRows.roi == string(roiName) & stepRows.step == string(stepName), :);
if isempty(row), txt = ''; return; end
if ismember('sig_holm', stepRows.Properties.VariableNames) && ~row.sig_holm(1)
    txt = 'n.s.';
else
    txt = star_str(row.paired_t_p_holm(1));
end
end

function draw_step_bracket(ax, x1, x2, y, h, txt)
if isempty(txt), return; end
plot(ax, [x1 x1 x2 x2], [y y+h y+h y], 'k-', 'LineWidth',0.6);
text(ax, mean([x1 x2]), y+h, txt, 'HorizontalAlignment','center', ...
    'VerticalAlignment','bottom','FontSize',8);
end

function make_paired_figure(pscTable, pipes, plotOrder, outRoot)
present = unique(cellstr(pscTable.roi))';
rois = plotOrder(ismember(plotOrder, present));
nR = numel(rois); nP = numel(pipes); armNames = {pipes.name};
fig = figure('Color','w','Position',[100 100 1300 600], 'Visible','off');
set(fig,'DefaultAxesFontName','Arial','DefaultTextFontName','Arial');
tiledlayout(2, ceil(nR/2), 'TileSpacing','compact', 'Padding','compact');
for r = 1:nR
    nexttile;
    T = pscTable(pscTable.roi == string(rois{r}), :);
    M = nan(height(T), nP);
    for p = 1:nP, M(:,p) = T.(['PSC_' pipes(p).name]); end
    hold on;
    for i = 1:size(M,1)
        plot(1:nP, M(i,:), '-', 'Color',[0.75 0.75 0.75], 'LineWidth',0.4);
    end
    mu = mean(M,1,'omitnan'); se = std(M,0,1,'omitnan')./sqrt(sum(isfinite(M),1));
    errorbar(1:nP, mu, se, 'k-o', 'LineWidth',1.5, 'CapSize',6, ...
        'MarkerFaceColor','k', 'MarkerSize',4);
    yline(0,'k:','LineWidth',0.5);
    xlim([0.7 nP+0.3]); set(gca,'XTick',1:nP,'XTickLabel',armNames,'FontSize',8);
    ylabel('PSC (%)','FontSize',9); title(rois{r},'Interpreter','none','FontSize',10);
    box off;
end
sgtitle('Motor PSC per subject across arms (supplementary)','FontName','Arial');
exportgraphics(fig, fullfile(outRoot,'MotorPSC_ROI_paired.png'), 'Resolution', 300);
try, exportgraphics(fig, fullfile(outRoot,'MotorPSC_ROI_paired.pdf'), 'ContentType','vector'); catch, end
close(fig);
end
