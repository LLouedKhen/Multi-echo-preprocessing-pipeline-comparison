# Multi-echo fMRI pipeline comparison: SimpleSum, Optcom, Tedana

Analysis scripts for a comparison of three ways of processing the same multi-echo fMRI data:

- **SimpleSum**: classic preprocessing of the summed echoes
- **Optcom**: tedana optimal combination, not denoised
- **Tedana**: tedana optimal combination + ME-ICA denoising

Each comparison is split into a combination step (Optcom minus SimpleSum) and a denoising step (Tedana minus Optcom).

The scripts start from preprocessed images. No data are included, and paths are set at the top of each file.

## Scripts

| Step | File | What it does |
|---|---|---|
| 01 | `step01_FirstLevel_FaceMotor_3pipelines.m` | First-level GLM (Face and Button press contrasts) |
| 02 | `step02_SecondLevel_FaceMotor_3pipelines.m` | Group one-sample t-tests |
| 03 | `step03_RunQC_tSNR_3pipelines.m` | Run-level QC: tSNR, DVARS, global signal, FD |
| 04 | `step04_Regional_tSNR_HarvardOxford.py` | Regional tSNR in the Harvard-Oxford atlas |
| 05 | `step05_Tedana_component_report.py` | Tedana components accepted and rejected, degrees of freedom |
| 06 | `step06_Warp_HO_atlas_to_native.m` | Atlas from MNI to native space |
| 07 | `step07_Regional_echo_weights.py` | Regional optimal-combination echo weights from T2* |
| 08 | `step08_Face_group_maps_SVC.m` | Face group maps, small-volume correction, overlap between pipelines |
| 09 | `step09_Motor_group_maps_SVC.m` | Same for the Button press contrast |
| 10 | `step10_Face_PSC.m` | Percent signal change in face ROIs |
| 11 | `step11_Motor_PSC.m` | Percent signal change in motor ROIs |
| 12 | `step12_FaceMotor_PSC_comparison_and_extra_statistics.py` | Face against Motor PSC change, tSNR against PSC, regional summaries |

Run them in the order of their numbers.

## Requirements

- MATLAB with SPM12, Statistics and Machine Learning Toolbox, Parallel Computing Toolbox
- Python 3 with `numpy`, `pandas`, `scipy`, `nibabel`, `nilearn`, `matplotlib`, `joblib`
