"""
step12_FaceMotor_PSC_comparison_and_extra_statistics.py
Open in Spyder and press Run. No arguments. Takes a few seconds.

Computes three sets of numbers in the manuscript from csv files written by
earlier steps. It reads no images.

PART A  "Face processing and motor response - benchmark effect comparison"
        (Methods: Cross-benchmark comparison)
  For each participant, PSC is averaged over the ROIs of each network:
    Face  = all 8 face ROIs
    Motor = the motor ROIs with a response under SimpleSum (one-sample t against
            zero on PSC_SimpleSum, p < .05 uncorrected, mean above zero). The
            script finds them from the data and prints which ones it took.
  Change at the Optcom step   = network PSC under Optcom minus under SimpleSum
  Change at the Tedana step   = network PSC under Tedana minus under Optcom
  The change is turned into a percentage in two ways, both reported:
    "group"   : divided by the GROUP mean PSC of the lower pipeline
                (SimpleSum for the Optcom step, Optcom for the Tedana step)
    "subject" : divided by each participant's OWN PSC under the lower pipeline
  Tests: one-sample t against zero per network; paired t, Motor against Face.

PART B  tSNR change against PSC change (four Spearman correlations)
  Per participant: whole-brain median tSNR difference at a step, averaged over
  the two runs of the face session (PB_xxx_02), against the network PSC change
  at the same step. Exploratory, uncorrected, as in the Methods.

PART C  Regional tSNR: two numbers in "Regional analysis"
  1. Across the Harvard-Oxford regions: Spearman between regional tSNR under
     Optcom and the percent gain at the denoising step.
  2. Median full-pipeline percent gain per compartment. The compartments are the
     ones of Figure 2 (same rule as in step13).

Output: PipelineQC/Results/FaceMotorComparison/
"""
import os
import numpy as np
import pandas as pd
from scipy import stats

QC = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC'
FACE_CSV = os.path.join(QC, 'Results', 'FacePSC', 'FacePSC_ROI_perSubject.csv')        # step10
MOTOR_CSV = os.path.join(QC, 'Results', 'MotorPSC', 'MotorPSC_ROI_perSubject.csv')     # step11
RUNQC_CSV = os.path.join(QC, 'Results', 'RunQC', 'RunLevel_QC_metrics.csv')            # step03
REGION_CSV = os.path.join(QC, 'Results', 'AtlasTimeseriesQC',
                          'HarvardOxford_TimeseriesQC_byRegion_summary.csv')           # step04
OUT = os.path.join(QC, 'Results', 'FaceMotorComparison')
os.makedirs(OUT, exist_ok=True)

ALPHA_RESPONSE = 0.05     # Methods: "one-sample p < .05, uncorrected" for a motor ROI to count as responding
FACE_SESSION = 2          # PB_xxx_02 = face session
PIPES = ['SimpleSum', 'Optcom', 'Tedana']
STEPS = {'Optcom step (Optcom - SimpleSum)': ('Optcom', 'SimpleSum'),
         'Tedana step (Tedana - Optcom)': ('Tedana', 'Optcom')}

lines = []
def out(*a):
    s = ' '.join(str(x) for x in a)
    print(s)
    lines.append(s)

# ------------------------------------------------------------------ PART A
out('=' * 78); out('PART A  PSC change, Face network against Motor network'); out('=' * 78)
face = pd.read_csv(FACE_CSV)
motor = pd.read_csv(MOTOR_CSV)

motor_rois = []
for roi, d in motor.groupby('roi'):
    v = d['PSC_SimpleSum'].dropna()
    t, p = stats.ttest_1samp(v, 0.0)
    keep = (p < ALPHA_RESPONSE) and (v.mean() > 0)
    out(f'  motor ROI {roi:14s} SimpleSum PSC mean {v.mean():6.3f}, t({len(v)-1}) = {t:5.2f}, p = {p:.4f}'
        f'  -> {"IN" if keep else "out"}')
    if keep:
        motor_rois.append(roi)
face_rois = sorted(face['roi'].unique())
out(f'\n  Face network : {len(face_rois)} ROIs: {", ".join(face_rois)}')
out(f'  Motor network: {len(motor_rois)} ROIs: {", ".join(motor_rois)}')

def network_mean(df, rois):
    d = df[df['roi'].isin(rois)]
    return d.groupby('subject')[[f'PSC_{p}' for p in PIPES]].mean()

F = network_mean(face, face_rois)
M = network_mean(motor, motor_rois)
subjects = sorted(set(F.dropna().index) & set(M.dropna().index))
F, M = F.loc[subjects], M.loc[subjects]
n = len(subjects)
out(f'  Participants with both networks: n = {n}')

rows = []
net_change = {}        # (network, step) -> per-participant PSC change, used in PART B
for step, (hi, lo) in STEPS.items():
    out(f'\n  --- {step} ---')
    pct = {}
    for name, N in (('Face', F), ('Motor', M)):
        d = N[f'PSC_{hi}'] - N[f'PSC_{lo}']
        net_change[(name, step)] = d
        pct[(name, 'group')] = 100.0 * d / N[f'PSC_{lo}'].mean()
        pct[(name, 'subject')] = 100.0 * d / N[f'PSC_{lo}']
    for norm in ('group', 'subject'):
        for name in ('Face', 'Motor'):
            v = pct[(name, norm)]
            t, p = stats.ttest_1samp(v, 0.0)
            out(f'  {name:5s} [{norm:7s} denominator]: mean {v.mean():+6.1f}%, t({n-1}) = {t:5.2f}, p = {p:.4f}')
            rows.append(dict(step=step, denominator=norm, test=f'{name} against zero',
                             mean_pct=v.mean(), t=t, df=n - 1, p=p))
        diff = pct[('Motor', norm)] - pct[('Face', norm)]
        t, p = stats.ttest_rel(pct[('Motor', norm)], pct[('Face', norm)])
        out(f'  Motor minus Face [{norm:7s} denominator]: {diff.mean():+6.1f} points, t({n-1}) = {t:5.2f}, p = {p:.4f}')
        rows.append(dict(step=step, denominator=norm, test='Motor minus Face (paired)',
                         mean_pct=diff.mean(), t=t, df=n - 1, p=p))
pd.DataFrame(rows).to_csv(os.path.join(OUT, 'FaceMotor_PSC_step_comparison.csv'), index=False)

# ------------------------------------------------------------------ PART B
out('\n' + '=' * 78); out('PART B  tSNR change against PSC change (Spearman, face session)'); out('=' * 78)
q = pd.read_csv(RUNQC_CSV)
q = q[q['session'] == FACE_SESSION]
tsnr = q.groupby('subj')[['tSNR_SS_med', 'tSNR_Opt_med', 'tSNR_Ted_med']].mean()
tsnr_change = {'Optcom step (Optcom - SimpleSum)': tsnr['tSNR_Opt_med'] - tsnr['tSNR_SS_med'],
               'Tedana step (Tedana - Optcom)': tsnr['tSNR_Ted_med'] - tsnr['tSNR_Opt_med']}
rows = []
for step in STEPS:
    for name in ('Face', 'Motor'):
        a = tsnr_change[step]
        b = net_change[(name, step)]
        common = sorted(set(a.dropna().index) & set(b.dropna().index))
        rho, p = stats.spearmanr(a.loc[common], b.loc[common])
        out(f'  {step:34s} {name:5s}: rho = {rho:+.2f}, p = {p:.3f}, n = {len(common)}')
        rows.append(dict(step=step, network=name, rho=rho, p=p, n=len(common)))
pd.DataFrame(rows).to_csv(os.path.join(OUT, 'tSNR_change_vs_PSC_change_Spearman.csv'), index=False)

# ------------------------------------------------------------------ PART C
out('\n' + '=' * 78); out('PART C  Regional tSNR'); out('=' * 78)

def compartment_of(region):          # same rule as in step13 (Figure 2)
    r = str(region).lower()
    if 'ventricle' in r or 'white matter' in r:
        return 'CSF / white matter'
    if any(k in r for k in ['thalamus', 'caudate', 'putamen', 'pallidum', 'accumbens',
                            'brain-stem', 'brainstem', 'hippocampus', 'amygdala']):
        return 'subcortical'
    if any(k in r for k in ['orbital', 'temporal pole', 'temporal fusiform', 'parahippocampal',
                            'frontal medial', 'subcallosal', 'inferior temporal',
                            'occipital fusiform', 'temporal occipital fusiform']):
        return 'dropout recovery'
    return 'cortex'

R = pd.read_csv(REGION_CSV)
x, y = 'mean_median_tSNR_Optcom', 'pct_change_median_tSNR_denoising'
d = R[[x, y]].dropna()
rho, p = stats.spearmanr(d[x], d[y])
out(f'  Optcom regional tSNR against % gain at the denoising step: rho = {rho:+.2f}, p = {p:.3f}, {len(d)} regions')
for col, label in (('pct_change_median_tSNR_combination', 'Optcom step'),
                   ('pct_change_median_tSNR_denoising', 'Tedana step'),
                   ('pct_change_median_tSNR_total', 'full pipeline')):
    out(f'  median % change across regions, {label:13s}: {R[col].median():+.1f}%   '
        f'(regions with a gain: {(R[col] > 0).sum()} of {R[col].notna().sum()})')
R['compartment'] = R['region'].map(compartment_of)
comp = R.groupby('compartment')['pct_change_median_tSNR_total'].agg(['count', 'median']).round(1)
out('\n  Full-pipeline % gain, median per compartment (compartments of Figure 2):')
out(comp.to_string())
comp.to_csv(os.path.join(OUT, 'Regional_tSNR_gain_by_compartment.csv'))

with open(os.path.join(OUT, 'step12_printout.txt'), 'w') as f:
    f.write('\n'.join(lines) + '\n')
print('\nSaved in', OUT)
