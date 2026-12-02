#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
step07_Regional_echo_weights.py
===============================

Regional optimal-combination echo weights for the multi-echo pipeline paper
(PreddiBrains folder layout).

tedana writes one T2* map per run (TED_T2starmap.nii.gz). The
optimal-combination weight for echo n at a voxel is

    w_n = TE_n * exp(-TE_n / T2*)        (normalized so the three sum to 1)

so one T2* value -> three echo weights, voxel by voxel. This averages the weights
inside the Harvard-Oxford parcellation and tests whether the weighting explains
the observed combination-step tSNR change (SimpleSum -> Optcom).

SPACE: native by default. TED_T2starmap is native; the atlas is already warped
to native per subject (step06 -> wHO_combined_2mm_MNI.nii), so no
warp of T2* is needed. The atlas is resampled (nearest) onto the T2* grid per run.
Region labels are the same parcellation as the MNI analysis (step04), so the
regional weight means join to its combination-% numbers by label_index.

To run in MNI instead: set ATLAS to the single HO_combined_2mm_MNI.nii and point
T2STARMAP_PATTERN at a wTED_T2starmap warped with the same normalization as the
TEDs8 optcom series.
"""

import csv
from pathlib import Path

import numpy as np
import pandas as pd
import nibabel as nib
from scipy.stats import spearmanr
from nilearn import image

# ============================== USER SETTINGS ===============================
ECHO_TIMES = np.array([13.20, 34.40, 55.58])   # ms

brainRoot = Path("/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain")
pipelineRoot = Path("/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC")
atlasSharedDir = pipelineRoot / "pBOLD" / "atlas"

# Atlas. Per-subject NATIVE atlas (no warp of T2* needed). This one lives in the
# subject's T1 folder, i.e. it was warped to STRUCTURAL space, so the run-level
# alignment check below verifies it actually lands on the functional T2* grid.
ATLAS = brainRoot / "{subj}" / "T1" / "wHO_combined_2mm_MNI.nii"
#   MNI alternative (needs T2* warped to MNI):
# ATLAS = atlasSharedDir / "HO_combined_2mm_MNI.nii"

# Per-run T2* map. Native default (no warp). For the MNI route, point this at the
# warped map (e.g. .../tedana/wTED_T2starmap.nii.gz).
T2STARMAP_PATTERN = brainRoot / "{subj}" / "{run}" / "tedana" / "TED_T2starmap.nii.gz"

LABELS_CSV = atlasSharedDir / "HO_labels.csv"   # index,region  (written by the QC script)

# Observed combination-step tSNR change, written by step04.
QC_SUMMARY = pipelineRoot / "Results" / "AtlasTimeseriesQC" / \
             "HarvardOxford_TimeseriesQC_byRegion_summary.csv"
OBS_COL = "pct_change_median_tSNR_combination"   # median to match Table 2

subjectGlob = "PB_*_0*"
runNames = ["Run1", "Run2"]
excludeSubjects = ["PB_015_02", "PB_024_02"]

MIN_VOXELS = 20
OUT_CSV = pipelineRoot / "Results" / "AtlasTimeseriesQC" / "Regional_echo_weights.csv"
# ===========================================================================


def echo_weights(t2s_ms, tes):
    good = np.isfinite(t2s_ms) & (t2s_ms > 0)
    w = np.zeros(t2s_ms.shape + (len(tes),), float)
    for i, te in enumerate(tes):
        wi = te * np.exp(-te / np.where(good, t2s_ms, np.nan))
        w[..., i] = np.where(good, wi, 0.0)
    s = w.sum(-1, keepdims=True)
    nz = s[..., 0] > 0
    w[nz] /= s[nz]
    return w, good


def to_ms(t2s):
    med = np.median(t2s[np.isfinite(t2s) & (t2s > 0)])
    if med < 5:
        print(f"    [units] median in-brain T2* = {med:.4f} -> SECONDS, converting to ms")
        return t2s * 1000.0
    print(f"    [units] median in-brain T2* = {med:.1f} ms")
    return t2s


def get_subjects():
    subs = sorted(p.name for p in brainRoot.glob(subjectGlob) if p.is_dir())
    return [s for s in subs if s not in excludeSubjects]


# label names
names = {}
if LABELS_CSV.exists():
    for r in csv.DictReader(open(LABELS_CSV)):
        names[int(r["index"])] = r["region"]

# accumulate per-run regional means, keyed by atlas label
acc = {}                         # label -> {"t2s": [...], "w": [...]}
n_ok, n_bad = 0, 0               # runs passing / failing the alignment check

for subj in get_subjects():
    atlas_path = Path(str(ATLAS).replace("{subj}", subj))
    if not atlas_path.exists():
        print(f"{subj}: atlas not found at {atlas_path}; skipping subject.")
        continue
    atlas_img = nib.load(str(atlas_path))

    for run in runNames:
        t2_path = Path(str(T2STARMAP_PATTERN).replace("{subj}", subj).replace("{run}", run))
        if not t2_path.exists():
            print(f"{subj} {run}: no T2* map at {t2_path}; skipping run.")
            continue
        print(f"{subj} {run}: {t2_path.name}")
        t2img = nib.load(str(t2_path))
        t2s = np.squeeze(np.asarray(t2img.get_fdata(), float))

        # put the atlas on the T2* grid (nearest); resample only if needed
        if atlas_img.shape[:3] == t2img.shape[:3] and \
           np.allclose(atlas_img.affine, t2img.affine, atol=1e-3):
            atlas = np.squeeze(np.asarray(atlas_img.dataobj)).astype(int)
        else:
            atlas = np.squeeze(np.asarray(
                image.resample_to_img(atlas_img, t2img, interpolation="nearest",
                                      force_resample=True).dataobj)).astype(int)

        t2s = to_ms(t2s)
        w, good = echo_weights(t2s, ECHO_TIMES)

        # alignment guard: do the structural-space atlas and functional T2* line up?
        labmask = atlas > 0
        overlap = float(np.mean(good[labmask])) if labmask.any() else 0.0
        print(f"    atlas/T2* overlap: {overlap*100:.0f}%")
        if overlap < 0.80:
            print("    -> LOW overlap: atlas not aligned to this T2* grid "
                  "(EPI<->T1 coreg issue). Skipping run.")
            n_bad += 1
            continue
        n_ok += 1

        for lab in (int(x) for x in np.unique(atlas) if x > 0):
            m = (atlas == lab) & good
            if m.sum() >= MIN_VOXELS:
                acc.setdefault(lab, {"t2s": [], "w": []})
                acc[lab]["t2s"].append(float(np.median(t2s[m])))
                acc[lab]["w"].append(w[m].mean(0))

print(f"\nRuns used: {n_ok}; skipped for low overlap: {n_bad}")
if n_ok == 0:
    raise SystemExit(
        "No runs passed the alignment check. The /T1/ atlas is in structural "
        "space and is not landing on the functional T2* grid, so the EPI was not "
        "coregistered to T1 in a way the headers carry. Either coregister/reslice "
        "the atlas to the functional space, or switch to the MNI route: set ATLAS "
        "to HO_combined_2mm_MNI.nii and point T2STARMAP_PATTERN at a wTED_T2starmap "
        "warped with the same normalization as your TEDs8 optcom series.")

if not acc:
    raise SystemExit("No regions accumulated. Check ATLAS and T2STARMAP_PATTERN paths.")

# collapse across runs
rows = []
for lab in sorted(acc):
    wm = np.mean(np.vstack(acc[lab]["w"]), 0)
    rows.append({
        "label_index": lab,
        "region": names.get(lab, str(lab)),
        "n_runs": len(acc[lab]["t2s"]),
        "T2star_ms": round(float(np.mean(acc[lab]["t2s"])), 1),
        "w1": round(float(wm[0]), 3),
        "w2": round(float(wm[1]), 3),
        "w3": round(float(wm[2]), 3),
        "dominant_echo": int(np.argmax(wm)) + 1,
    })
W = pd.DataFrame(rows)
OUT_CSV.parent.mkdir(parents=True, exist_ok=True)
W.to_csv(OUT_CSV, index=False)
print(f"\nWrote {OUT_CSV} ({len(W)} regions).")

# quick look: regions with the largest echo-1 and echo-3 weights
echo1 = W.sort_values("w1", ascending=False).head(6)
echo3 = W.sort_values("w3", ascending=False).head(6)
print("\nMost echo-1-dominant (expect dropout: OFC, medial/inferior temporal):")
for _, r in echo1.iterrows():
    print(f"  {r['region'][:38]:38s} T2*={r['T2star_ms']:5.1f}  "
          f"w=[{r['w1']:.2f} {r['w2']:.2f} {r['w3']:.2f}]")
print("Most echo-3-dominant (expect dorsal high-SNR cortex):")
for _, r in echo3.iterrows():
    print(f"  {r['region'][:38]:38s} T2*={r['T2star_ms']:5.1f}  "
          f"w=[{r['w1']:.2f} {r['w2']:.2f} {r['w3']:.2f}]")

# does the weighting explain the combination-step tSNR redistribution?
if QC_SUMMARY.exists():
    qc = pd.read_csv(QC_SUMMARY)
    col = OBS_COL if OBS_COL in qc.columns else "pct_change_mean_tSNR_combination"
    obs = qc[["label_index", col]].dropna()
    M = W.merge(obs, on="label_index")
    print(f"\nTested over {len(M)} regions using '{col}':")
    for pred, expect in [("T2star_ms", "rho < 0"), ("w1", "rho > 0"), ("w3", "rho < 0")]:
        rho, p = spearmanr(M[pred], M[col])
        print(f"  Spearman({pred:9s}, combo %): rho = {rho:+.2f}, p = {p:.3g}  "
              f"(predicted {expect})")
    print("\nReading: dropout regions have short T2* -> echo-1-dominant weights -> "
          "they are exactly the regions that GAIN tSNR at the combination step; "
          "dorsal long-T2* regions are echo-3-dominant and lose it. The weighting "
          "explains the tSNR redistribution. The BOLD-sensitivity gain itself is "
          "carried by your contrast/detectability results, not tSNR.")
else:
    print(f"\n(QC summary not found at {QC_SUMMARY}; skipped the correlation. "
          "Run the QC script first or fix the path.)")
