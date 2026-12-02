"""
step05_Tedana_component_report.py
Collects, per run, what tedana kept and discarded, for the multi-echo pipeline paper.

Run:  open in Spyder and press Run. No arguments. Set ROOT below.

For every ROOT/PB_xxx_xx/RunN/tedana/ folder it reads three files tedana wrote:
  TED_desc-PCA_metrics.tsv     -> number of PCA components retained
  TED_desc-tedana_metrics.tsv  -> per ICA component: accepted or rejected,
                                  'variance explained', kappa, rho
  TED_desc-ICA_mixing.tsv      -> one row per volume, so its row count is the
                                  number of volumes in the run

Output: tedana_component_report_perRun.csv (in ROOT), one row per run, and a
printed summary: all runs together, then each session separately.

DEGREES OF FREEDOM, what the numbers mean
  A run with N volumes gives the model N data points. Every regressor in the
  first-level model uses up one of them, and so does every component tedana
  removed. What is left is the "remaining degrees of freedom".
    N_MODEL_COLUMNS_PER_RUN = 28. This is the first-level design per run:
        3 task regressors + 18 physiological + 6 motion + 1 constant = 28
        (the full two-run design is 56 columns wide, 56 / 2 = 28).
        If the design changes, change this one number.
    dof_pct_before_denoising = 100 * (N - 28) / N
        -> what SimpleSum and Optcom keep
    dof_pct_after_denoising  = 100 * (N - 28 - rejected components) / N
        -> what Tedana keeps
  The high-pass filter and the AR(1) noise model in SPM also cost degrees of
  freedom. They are the same for the three pipelines, so they are left out here.
"""
import os, glob
import pandas as pd

ROOT = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain'
OUT_DIR = '/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC/Results/TedanaComponents'
os.makedirs(OUT_DIR, exist_ok=True)
OUT = os.path.join(OUT_DIR, 'tedana_component_report_perRun.csv')
N_MODEL_COLUMNS_PER_RUN = 28      # see the note above

found = sorted(glob.glob(os.path.join(ROOT, 'PB_*', 'Run*', 'tedana', '*desc-tedana_metrics.tsv')))
if not found:
    found = sorted(glob.glob(os.path.join(ROOT, '**', '*desc-tedana_metrics.tsv'), recursive=True))
if not found:
    raise SystemExit(f'No *desc-tedana_metrics.tsv found under {ROOT}')

rows = []
for metrics in found:
    folder = os.path.dirname(metrics)
    parts = folder.split(os.sep)
    subject = next((p for p in parts if p.startswith('PB_')), '')
    run = next((p for p in parts if p.startswith('Run')), '')
    ica = pd.read_csv(metrics, sep='\t')
    cls = ica['classification'].str.lower()
    var = ica['variance explained']
    rej = cls == 'rejected'
    acc = cls == 'accepted'
    row = dict(subject=subject, session=subject[-2:], run=run, folder=folder,
               n_ica=len(ica),
               n_accepted=int(acc.sum()),
               n_rejected=int(rej.sum()),
               n_other=int((~acc & ~rej).sum()),          # anything not accepted/rejected; expected 0
               var_rejected_pct=float(var[rej].sum()),
               var_accepted_pct=float(var[acc].sum()))
    if 'kappa' in ica and 'rho' in ica:
        row['rejected_rho_gt_kappa'] = int((ica.loc[rej, 'rho'] > ica.loc[rej, 'kappa']).sum())
    pca = glob.glob(os.path.join(folder, '*desc-PCA_metrics.tsv'))
    if pca:
        pc = pd.read_csv(pca[0], sep='\t')
        row['n_pca_rows'] = len(pc)
        if 'classification' in pc:
            row['n_pca'] = int((pc['classification'].str.lower() == 'accepted').sum())
        else:
            row['n_pca'] = len(pc)
    mix = glob.glob(os.path.join(folder, '*desc-ICA_mixing.tsv'))
    if mix:
        n_vol = len(pd.read_csv(mix[0], sep='\t'))
        row['n_volumes'] = n_vol
        row['dof_pct_before_denoising'] = 100.0 * (n_vol - N_MODEL_COLUMNS_PER_RUN) / n_vol
        row['dof_pct_after_denoising'] = 100.0 * (n_vol - N_MODEL_COLUMNS_PER_RUN - row['n_rejected']) / n_vol
    rows.append(row)

df = pd.DataFrame(rows).sort_values(['subject', 'run'])
df.to_csv(OUT, index=False)
print(f'{len(df)} runs from {df["subject"].nunique()} session folders -> {OUT}\n')

def summ(d, col, fmt='{:.0f}'):
    if col not in d or d[col].dropna().empty:
        return 'n/a'
    v = d[col].dropna()
    return f"median {fmt.format(v.median())} (range {fmt.format(v.min())} to {fmt.format(v.max())})"

def report(d, title):
    print(f'--- {title}: {len(d)} runs ---')
    print('volumes per run:              ', summ(d, 'n_volumes'))
    print('PCA components retained:      ', summ(d, 'n_pca'))
    print('ICA components:               ', summ(d, 'n_ica'))
    print('accepted:                     ', summ(d, 'n_accepted'))
    print('rejected:                     ', summ(d, 'n_rejected'))
    print('variance explained, rejected: ', summ(d, 'var_rejected_pct', '{:.1f}'), '%')
    print('variance explained, accepted: ', summ(d, 'var_accepted_pct', '{:.1f}'), '%')
    print('remaining dof, SimpleSum/Optcom:', summ(d, 'dof_pct_before_denoising', '{:.1f}'), '%')
    print('remaining dof, Tedana:          ', summ(d, 'dof_pct_after_denoising', '{:.1f}'), '%')
    print()

report(df, 'ALL RUNS')
for ses, d in df.groupby('session'):
    report(d, f'SESSION _{ses}')

# checks
bad = df[df['n_accepted'] + df['n_rejected'] != df['n_ica']]
print('CHECK accepted + rejected = total ICA components in every run:', 'yes' if bad.empty else f'NO, {len(bad)} runs differ')
if 'n_pca' in df:
    bad2 = df[df['n_pca'] != df['n_ica']]
    print('CHECK PCA components retained = ICA components in every run:  ', 'yes' if bad2.empty else f'NO, {len(bad2)} runs differ')
top = df.sort_values('n_ica', ascending=False).head(3)
print('\nThree runs with the most components:')
print(top[['subject', 'run', 'n_ica', 'n_accepted', 'n_rejected'] + (['n_volumes'] if 'n_volumes' in df else [])].to_string(index=False))
