#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
step04_Regional_tSNR_HarvardOxford.py
=====================================

Atlas-level SimpleSum vs Tedana QC from the actual preprocessed time series,
plus per-region SPM baseline (session-constant beta) projection.

Design choices:
  1. Tedana file selection is hard-pinned to the SMOOTHED, NORMALIZED denoised
     series (s8 / TEDs8). A missing matched file makes the run SKIP rather than
     silently falling back to the native unsmoothed file, which would make that
     one run a smoothed-vs-unsmoothed comparison.
  2. The atlas is resampled ONCE on a shared grid. Both pipelines are asserted
     to share grid (shape + affine); if they do not, the run is skipped and
     logged, because per-pipeline atlas resampling would compare different
     voxel sets per region.
  3. Each series is grand-mean scaled within the shared mask before computing
     scale-dependent metrics (mean intensity, temporal SD, regional DVARS),
     so those are comparable across pipelines. tSNR and CV are scale-invariant
     and unaffected.
  4. SPM baseline image. For each first-level model, the session-constant
     beta columns are found BY NAME in SPM.mat (not by hardcoded index, which
     differs between pipelines because they have different numbers of confound
     regressors), averaged across sessions, grand-mean scaled, and projected
     onto Harvard-Oxford for regional comparison.

Note on CV: coefficient of variation = temporal SD / mean signal, i.e. the
inverse of tSNR. It is reported for completeness but is redundant with tSNR.

Required packages: numpy, pandas, scipy, nibabel, nilearn, matplotlib
Optional for baseline extraction: the SPM.mat files from the first-level models.
"""

import os
import gzip
import shutil
import tempfile
import warnings
from pathlib import Path

import numpy as np
import pandas as pd
import nibabel as nib
from scipy import stats
from scipy.io import loadmat

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

from nilearn import datasets, image, plotting

warnings.filterwarnings("ignore")


# =============================================================================
# USER SETTINGS
# =============================================================================

brainRoot = Path("/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/Brain")
pipelineRoot = Path("/Users/sysadmin/Documents/PreddiBrains/Output/Imaging/PipelineQC")

outResults = pipelineRoot / "Results" / "AtlasTimeseriesQC"
outFigures = pipelineRoot / "Figures" / "AtlasTimeseriesQC"
outResults.mkdir(parents=True, exist_ok=True)
outFigures.mkdir(parents=True, exist_ok=True)

# Shared atlas folder, also read by the pBOLD pipeline. The combined atlas is
# written here so both analyses use ONE parcellation. After this script runs,
# re-run step06_Warp_HO_atlas_to_native.m to regenerate each subject's native
# wHO_combined_2mm_MNI.nii from this MNI atlas, then re-run pBOLD.
atlasSharedDir = pipelineRoot / "pBOLD" / "atlas"

subjectGlob = "PB_*_0*"
runNames = ["Run1", "Run2"]
excludeSubjects = ["PB_015_02", "PB_024_02"]

# REDO Nov 2026: the classic images are now in RunN itself. "" means the run folder.
simpleFolder = ""
tedanaFolder = "tedana"

# SimpleSum: smoothed, normalized SPM 3D series.
# s8TCPBNC* (NC session) and s8STCPBFA* (FA session); the tedana series are in
# RunN/tedana and start with TEDs8, so "s8*.nii" in RunN finds the classic series only.
simplePatterns = [
    "s8STC*.nii",
    "s8TC*.nii",
]

# Tedana: smoothed, normalized denoised series ONLY.
# Deliberately no native (TED_desc-denoised_bold) fallback: matching the
# smoothing/normalization stage is required for a fair comparison. A missing
# matched file will cause the run to skip and be logged.
tedanaPatterns = [
    "TEDs8TEDw*desc-denoised_bold*.nii",
    "TEDs8TEDwu*desc-denoised_bold*.nii.gz",
    "*s8*desc-denoised_bold*.nii",
    "*s8*desc-denoised_bold*.nii.gz",
]

# Optcom: smoothed, normalized optimally combined series (NOT denoised). Same
# tedana folder, same s8 prefix, optcom instead of denoised. This is the middle
# arm that splits combination (SimpleSum->Optcom) from ICA denoising
# (Optcom->Tedana).
optcomPatterns = [
    "TEDs8TEDw*desc-optcom_bold*.nii",
    "TEDs8TEDwu*desc-optcom_bold*.nii.gz",
    "*s8*desc-optcom_bold*.nii",
    "*s8*desc-optcom_bold*.nii.gz",
]

# Three arms and the pairwise contrasts that decompose the full effect.
PIPELINES = ["SimpleSum", "Optcom", "Tedana"]
# (label, higher arm, lower arm): delta = higher - lower
CONTRASTS = [
    ("combination", "Optcom", "SimpleSum"),   # echo combination only
    ("denoising",   "Tedana", "Optcom"),      # ICA denoising only
    ("total",       "Tedana", "SimpleSum"),   # full pipeline (legacy)
]

# First-level model directories (for baseline-beta extraction).
# These hold SPM.mat + beta_*.nii. Set to the folders the first-level script
# (step01) wrote. One per pipeline; {subj} is substituted.
firstLevelDirs = {
    "SimpleSum": brainRoot / "{subj}" / "ResultsPBFA_ModelSanity",
    "Optcom":    brainRoot / "{subj}" / "ResultsPBFA_ModelSanityOptcom",
    "Tedana":    brainRoot / "{subj}" / "ResultsPBFA_ModelSanityTed",
}
# Substring (case-insensitive) identifying the session-constant columns in
# SPM.xX.name. SPM names them like 'Sn(1) constant'.
constantNameToken = "constant"

cropToCommonLength = True

# REDO Nov 2026: runs computed at the same time.
# 2: one run of 510 volumes holds three series of about 1.2 GB each (32-bit
# values), plus about 1.5 GB while a series is rescaled and its metrics are
# computed, so about 5 GB per run. Two at once = about 10 GB of the 16 GB.
# Three would not fit. Set 1 to compute one run at a time, as before.
N_JOBS = 2
GRAND_MEAN_TARGET = 1000.0   # grand-mean scaling target

atlasName = "HarvardOxford"
minVoxelsPerRegion = 20

# Regional metrics to map. Scale-invariant ones are the trustworthy headline.
mapMetrics = [
    "mean_tSNR",      # scale-invariant, primary
    "cv",             # scale-invariant, inverse of tSNR (redundant, optional)
    "mean_intensity", # scale-dependent; comparable only after grand-mean scaling
]

topN = 20
DPI = 300
diffCmap = "RdBu_r"

plt.rcParams.update({
    "font.family": "Arial", "font.size": 10, "axes.labelsize": 10,
    "axes.titlesize": 11, "xtick.labelsize": 9, "ytick.labelsize": 9,
    "axes.linewidth": 0.8, "xtick.major.width": 0.7, "ytick.major.width": 0.7,
    "figure.facecolor": "white", "axes.facecolor": "white",
})


# =============================================================================
# SMALL HELPERS
# =============================================================================

def save_figure(fig, basename):
    png = outFigures / f"{basename}.png"
    fig.savefig(png, dpi=DPI, bbox_inches="tight")
    try:
        fig.savefig(outFigures / f"{basename}.pdf", bbox_inches="tight")
    except Exception:
        pass
    plt.close(fig)
    print(f"Saved figure: {png}")


def get_subjects():
    d = sorted([p for p in brainRoot.glob(subjectGlob) if p.is_dir()])
    subs = [p.name for p in d]
    return [s for s in subs if s not in excludeSubjects]


def strip_gz_if_needed(pathName):
    pathName = Path(pathName)
    if not str(pathName).endswith(".nii.gz"):
        return pathName
    tmpDir = Path(tempfile.gettempdir()) / "PB_atlas_qc_unzipped"
    tmpDir.mkdir(exist_ok=True)
    outName = tmpDir / pathName.name.replace(".nii.gz", ".nii")
    if not outName.exists():
        with gzip.open(pathName, "rb") as f_in, open(outName, "wb") as f_out:
            shutil.copyfileobj(f_in, f_out)
    return outName


def find_files(folder, patterns):
    folder = Path(folder)
    for pat in patterns:
        files = sorted([f for f in folder.glob(pat) if f.is_file()])
        if files:
            return files
    return []


def grids_match(imgA, imgB, tol=1e-3):
    """True if two nibabel images share shape (first 3 dims) and affine."""
    if imgA.shape[:3] != imgB.shape[:3]:
        return False
    return np.allclose(imgA.affine, imgB.affine, atol=tol)


def grand_mean_scale_series(data4d, mask3d, target=GRAND_MEAN_TARGET):
    """Scale a 4D series so its in-mask grand mean equals target."""
    vals = data4d[mask3d, :]
    gm = np.nanmean(vals[np.isfinite(vals)])
    if not np.isfinite(gm) or gm == 0:
        return data4d
    return data4d * (target / gm)


# =============================================================================
# LOAD TIMESERIES
# =============================================================================

def load_timeseries(files):
    if isinstance(files, (str, Path)):
        files = [Path(files)]
    files = sorted([Path(f) for f in files])
    if not files:
        raise RuntimeError("No files given to load_timeseries.")

    fourD, threeD = [], []
    for f in files:
        f2 = strip_gz_if_needed(f)
        img = nib.load(str(f2))
        dat = img.get_fdata(dtype=np.float32)
        if dat.ndim == 4:
            fourD.append((f2, img, dat))
        elif dat.ndim == 3:
            threeD.append(f)
        else:
            raise RuntimeError(f"Unexpected dimensionality {dat.shape}: {f}")

    if fourD:
        fourD = sorted(fourD, key=lambda x: (
            "desc-denoised_bold" not in x[0].name,
            ("s8" not in x[0].name and "TEDs8" not in x[0].name),
            len(x[0].name),
        ))
        chosen, img, dat = fourD[0]
        if len(fourD) > 1:
            print(f"  Multiple 4D files found; using: {chosen.name}")
        return dat, img, "4D", chosen.name

    vols, refImg = [], None
    for f in threeD:
        f2 = strip_gz_if_needed(f)
        img = nib.load(str(f2))
        dd = img.get_fdata(dtype=np.float32)
        if dd.ndim != 3:
            raise RuntimeError(f"Expected 3D in series, got {dd.shape}: {f}")
        if refImg is None:
            refImg = img
        vols.append(dd)
    data = np.stack(vols, axis=3)
    return data, refImg, "3D_series", files[0].name


def find_pipeline_timeseries(subj, runName):
    """Return {arm: files} for the three arms, or {} if any folder is missing."""
    runDir = brainRoot / subj / runName
    simpleDir = runDir / simpleFolder
    tedDir = runDir / tedanaFolder
    if not simpleDir.exists() or not tedDir.exists():
        return {}
    return {
        "SimpleSum": find_files(simpleDir, simplePatterns),
        "Optcom":    find_files(tedDir, optcomPatterns),
        "Tedana":    find_files(tedDir, tedanaPatterns),
    }


# =============================================================================
# ATLAS
# =============================================================================

def _save_canonical_atlas(atlasImg, labels):
    """Write the combined atlas and its label table to the shared atlas folder
    so the pBOLD pipeline uses the SAME parcellation. The native warp
    (step06_Warp_HO_atlas_to_native.m) reads HO_combined_2mm_MNI.nii from here.
    """
    try:
        atlasSharedDir.mkdir(parents=True, exist_ok=True)
        niiOut = atlasSharedDir / "HO_combined_2mm_MNI.nii"
        nib.save(atlasImg, str(niiOut))
        labOut = atlasSharedDir / "HO_labels.csv"
        pd.DataFrame({"index": list(range(len(labels))), "region": labels}).to_csv(
            labOut, index=False)
        print(f"  Wrote canonical atlas: {niiOut}")
        print(f"  Wrote labels:         {labOut}")
        print("  To bring pBOLD onto this atlas: re-run PB_warp_HO_to_native.m "
              "then PB_pBOLD_byRun.py.")
    except Exception as e:
        print(f"  Could not write canonical atlas: {e}")


def load_harvard_oxford():
    """Combined Harvard-Oxford atlas that PRESERVES the fine cortical parcellation.

    The HO subcortical atlas carries two whole-ribbon labels, 'Left Cerebral
    Cortex' and 'Right Cerebral Cortex', that span the entire cortex. Writing
    the subcortical atlas on top of the cortical one would let those two labels
    overwrite all 48 cortical regions.

    The 48-region cortical parcellation is therefore the base, and ONLY the
    voxels cortex leaves empty are filled with the deep structures (white
    matter, ventricles, thalamus, caudate, putamen, pallidum, hippocampus,
    amygdala, accumbens, brainstem). The 'Cerebral Cortex' labels are dropped
    because the cortical atlas already covers the ribbon. Result: ~48 cortical
    + ~17 deep = ~65 regions.
    """
    print("Loading Harvard-Oxford atlas (cortex-preserving combination)...")
    cort = datasets.fetch_atlas_harvard_oxford("cort-maxprob-thr25-2mm")
    sub = datasets.fetch_atlas_harvard_oxford("sub-maxprob-thr25-2mm")
    cortImg = image.load_img(cort.maps)
    subImg = image.load_img(sub.maps)
    subRs = image.resample_to_img(subImg, cortImg, interpolation="nearest",
                                  force_resample=True)
    cortData = cortImg.get_fdata().astype(int)
    subData = subRs.get_fdata().astype(int)
    cortLabels, subLabels = list(cort.labels), list(sub.labels)

    # Blanket whole-ribbon labels to drop; the fine cortical atlas covers these.
    DROP_TOKENS = ["cerebral cortex"]

    combined = cortData.copy()        # cortical labels 1..48, 0 = background
    labels = list(cortLabels)         # labels[i] is the name for value i
    nextIdx = len(cortLabels)         # deep-structure indices continue after cortex
    keptSub = []
    for subVal in range(1, len(subLabels)):
        name = subLabels[subVal]
        if any(tok in name.lower() for tok in DROP_TOKENS):
            continue
        # fill only where the cortical atlas is empty, so cortex wins the ribbon
        fill = (subData == subVal) & (combined == 0)
        if not np.any(fill):
            continue
        combined[fill] = nextIdx
        labels.append(name)
        keptSub.append(name)
        nextIdx += 1

    nCort = int(np.sum(np.unique(cortData) > 0))
    print(f"  Cortical regions preserved: {nCort}")
    print(f"  Deep structures kept ({len(keptSub)}): {', '.join(keptSub)}")
    print(f"  Total regions: {nextIdx - 1}")

    atlasImg = nib.Nifti1Image(combined.astype(np.int16), cortImg.affine,
                               cortImg.header)
    _save_canonical_atlas(atlasImg, labels)
    return atlasImg, labels


def resample_atlas_to_data(atlasImg, refImg):
    atlasRs = image.resample_to_img(atlasImg, refImg, interpolation="nearest", force_resample=True)
    return atlasRs.get_fdata().astype(int)


# =============================================================================
# REGIONAL METRICS
# =============================================================================

def compute_region_metrics(data4d, atlasData, labels):
    rows = []
    regionIds = sorted([int(x) for x in np.unique(atlasData) if int(x) > 0])
    for lab in regionIds:
        regionMask = atlasData == lab
        if np.sum(regionMask) < minVoxelsPerRegion:
            continue
        Y = data4d[regionMask, :]
        goodVox = np.all(np.isfinite(Y), axis=1) & (np.std(Y, axis=1) > 0)
        Y = Y[goodVox, :]
        if Y.shape[0] < minVoxelsPerRegion or Y.shape[1] < 3:
            continue

        regionTC = np.nanmean(Y, axis=0)
        meanIntensity = float(np.nanmean(Y))
        temporalSD = float(np.nanstd(regionTC, ddof=1))
        cv = float(temporalSD / meanIntensity) if meanIntensity != 0 else np.nan

        voxelMean = np.nanmean(Y, axis=1)
        voxelSD = np.nanstd(Y, axis=1, ddof=1)
        with np.errstate(divide="ignore", invalid="ignore"):
            voxelTSNR = voxelMean / voxelSD
        voxelTSNR = voxelTSNR[np.isfinite(voxelTSNR)]
        meanTSNR = float(np.nanmean(voxelTSNR))
        medianTSNR = float(np.nanmedian(voxelTSNR))

        dY = np.diff(Y, axis=1)
        regionalDVARS = float(np.nanmean(np.sqrt(np.nanmean(dY ** 2, axis=0))))

        p02, p98 = np.nanpercentile(Y, 2), np.nanpercentile(Y, 98)
        regionName = labels[lab] if lab < len(labels) else f"Region_{lab}"

        rows.append({
            "atlas": atlasName, "label_index": lab, "region": regionName,
            "n_voxels": int(Y.shape[0]), "n_timepoints": int(Y.shape[1]),
            "mean_intensity": meanIntensity, "temporal_sd": temporalSD, "cv": cv,
            "mean_tSNR": meanTSNR, "median_tSNR": medianTSNR,
            "regional_dvars": regionalDVARS,
            "robust_intensity_range": float(p98 - p02),
        })
    return pd.DataFrame(rows)


# =============================================================================
# MAIN EXTRACTION (timeseries)
# =============================================================================

def process_one_run(subj, runName, atlasArr, atlasAffine, labels):
    """One run: load the three series, compute the regional and whole-brain
    metrics. Same computations as before, moved into a function so that
    several runs can be computed at the same time.
    Returns a dict: region tables, the whole-brain row, a 'missing' row if the
    run could not be used, the printed lines, and the reference file name."""
    atlasImg = nib.Nifti1Image(atlasArr, atlasAffine)   # rebuilt here: plain arrays travel to a worker safely
    log = [f"\nSubject {subj}, {runName}"]
    res = {"regions": [], "whole": None, "missing": None, "ref_file": None, "log": log}

    files = find_pipeline_timeseries(subj, runName)
    if not files or any(not files.get(p) for p in PIPELINES):
        log.append("  Missing one or more arms (SimpleSum/Optcom/Tedana).")
        res["missing"] = {"subject": subj, "run": runName,
                          **{f"missing_{p}": (not files.get(p)) for p in PIPELINES}}
        return res
    try:
        loaded = {}
        for p in PIPELINES:
            d, img, mode, name = load_timeseries(files[p])
            loaded[p] = {"data": d, "img": img, "mode": mode, "name": name}
    except Exception as e:
        log.append(f"  Could not load data: {e}")
        res["missing"] = {"subject": subj, "run": runName, "load_error": str(e)}
        return res

    for p in PIPELINES:
        log.append(f"  {p:9s}: {loaded[p]['mode']} {loaded[p]['data'].shape} [{loaded[p]['name']}]")

    # --- shared-grid requirement across all three arms ---------------
    ref = loaded["SimpleSum"]["img"]
    if any(not grids_match(ref, loaded[p]["img"]) for p in PIPELINES):
        log.append("  Grids differ between arms; skipping run.")
        res["missing"] = {"subject": subj, "run": runName, "grid_mismatch": True}
        return res

    # --- match time dimension across arms ----------------------------
    nts = [loaded[p]["data"].shape[3] for p in PIPELINES]
    if len(set(nts)) > 1:
        if cropToCommonLength:
            nt = min(nts)
            log.append(f"  Time mismatch {nts}; cropping all to {nt}.")
            for p in PIPELINES:
                loaded[p]["data"] = loaded[p]["data"][..., :nt]
        else:
            log.append("  Time mismatch and cropToCommonLength=False; skipping.")
            return res

    # atlas on the grid of this run (nearest neighbor; the grid is the same
    # 2 mm MNI grid for every run, so this gives the same labels every time)
    atlasData = resample_atlas_to_data(atlasImg, ref)

    # --- shared mask: finite and nonzero in ALL three arms (1st vol) --
    mask = np.ones(ref.shape[:3], dtype=bool)
    for p in PIPELINES:
        v0 = loaded[p]["data"][..., 0]
        mask &= np.isfinite(v0) & (v0 != 0)

    for p in PIPELINES:
        loaded[p]["data"] = grand_mean_scale_series(loaded[p]["data"], mask)
        # memory only: nibabel keeps a second copy of a 4D file inside the image
        # object; it is not used after this point, so it is released here.
        try:
            loaded[p]["img"].uncache()
        except Exception:
            pass

    # regional metrics per arm
    for p in PIPELINES:
        met = compute_region_metrics(loaded[p]["data"], atlasData, labels)
        met["subject"] = subj; met["run"] = runName
        met["pipeline"] = p; met["source_mode"] = loaded[p]["mode"]
        res["regions"].append(met)

    # whole-brain median tSNR/DVARS per arm (for Table 1 decomposition)
    wb = {"subject": subj, "run": runName}
    for p in PIPELINES:
        d = loaded[p]["data"]
        mu = d.mean(axis=3); sd = d.std(axis=3, ddof=1)
        tsnr = np.divide(mu, sd, out=np.zeros_like(mu), where=sd > 0)
        wb[f"wholebrain_median_tSNR_{p}"] = float(np.nanmedian(tsnr[mask]))
        dv = np.sqrt(np.nanmean(np.diff(d[mask, :], axis=1) ** 2, axis=0))
        wb[f"wholebrain_mean_DVARS_{p}"] = float(np.nanmean(dv))
    res["whole"] = wb
    res["ref_file"] = str(sorted(Path(f) for f in files["SimpleSum"])[0])
    log.append("  done")
    return res


def extract_all_region_metrics(atlasImg, labels):
    from joblib import Parallel, delayed
    subjects = get_subjects()
    print(f"Found subjects: {len(subjects)}")
    jobs = [(subj, runName) for subj in subjects for runName in runNames]
    print(f"{len(jobs)} runs, {N_JOBS} at the same time. "
          "The details of every run are printed together when all runs have finished.")

    atlasArr = np.asarray(atlasImg.get_fdata()).astype(np.int16)
    atlasAffine = np.asarray(atlasImg.affine)
    # verbose=10 prints a progress line ("Done x out of y") as runs finish
    results = Parallel(n_jobs=N_JOBS, backend="loky", verbose=10)(
        delayed(process_one_run)(subj, runName, atlasArr, atlasAffine, list(labels))
        for subj, runName in jobs)

    allRows, missingRows, wholeRows = [], [], []
    refFile = None
    for k, res in enumerate(results, 1):
        print("\n".join(res["log"]) + f"   [{k}/{len(jobs)}]", flush=True)
        allRows.extend(res["regions"])
        if res["whole"] is not None:
            wholeRows.append(res["whole"])
        if res["missing"] is not None:
            missingRows.append(res["missing"])
        if refFile is None and res["ref_file"] is not None:
            refFile = res["ref_file"]

    sharedRefImg = None
    sharedAtlasData = None
    if refFile is not None:
        sharedRefImg = nib.load(refFile)
        sharedAtlasData = resample_atlas_to_data(atlasImg, sharedRefImg)

    if missingRows:
        pd.DataFrame(missingRows).to_csv(outResults / "MissingRuns_AtlasTimeseriesQC.csv", index=False)
    if not allRows:
        raise RuntimeError("No regional metrics extracted.")

    if wholeRows:
        W = pd.DataFrame(wholeRows)
        for m in ["median_tSNR", "mean_DVARS"]:
            base = "wholebrain_" + m
            for (lab, hi, lo) in CONTRASTS:
                a, b = f"{base}_{lo}", f"{base}_{hi}"
                if a in W.columns and b in W.columns:
                    W[f"{base}_delta_{lab}"] = W[b] - W[a]
                    W[f"{base}_pct_{lab}"] = 100 * (W[b] - W[a]) / W[a].replace(0, np.nan)
        W.to_csv(outResults / "WholeBrain_QC_byRun_3way.csv", index=False)
        # whole-brain paired summary
        wbsum = []
        for m in ["median_tSNR", "mean_DVARS"]:
            base = "wholebrain_" + m
            for (lab, hi, lo) in CONTRASTS:
                d = W[f"{base}_delta_{lab}"].astype(float).dropna().values
                a = W[f"{base}_{lo}"].astype(float).dropna().values
                row = {"metric": m, "contrast": lab,
                       f"mean_{lo}": float(np.nanmean(W[f'{base}_{lo}'])),
                       f"mean_{hi}": float(np.nanmean(W[f'{base}_{hi}'])),
                       "mean_delta": float(np.nanmean(d)),
                       "median_delta": float(np.nanmedian(d)),
                       "pct_change": float(100 * np.nanmean(d) / np.nanmean(a)) if np.nanmean(a) else np.nan}
                if len(d) >= 3:
                    xlo = W[f"{base}_{lo}"].astype(float).values
                    xhi = W[f"{base}_{hi}"].astype(float).values
                    ok = np.isfinite(xlo) & np.isfinite(xhi)
                    tval, pval = stats.ttest_rel(xhi[ok], xlo[ok])
                    row["paired_t"] = tval; row["paired_p"] = pval
                    row["cohens_dz"] = np.nanmean(d) / np.nanstd(d, ddof=1)
                wbsum.append(row)
        pd.DataFrame(wbsum).to_csv(outResults / "WholeBrain_QC_summary_3way.csv", index=False)
        print("Saved whole-brain 3-way QC tables.")

    T = pd.concat(allRows, ignore_index=True)
    T.to_csv(outResults / "HarvardOxford_TimeseriesQC_byRegion_byRun_long.csv", index=False)
    print(f"\nSaved long table. Shared reference grid: {sharedRefImg.shape[:3] if sharedRefImg is not None else 'n/a'}")
    return T, sharedRefImg, sharedAtlasData


# =============================================================================
# SPM BASELINE (session-constant beta)
# =============================================================================

def find_constant_betas(spmMatPath):
    """
    Read SPM.mat and return (indices, names) of the session-constant columns,
    found BY NAME (e.g. 'Sn(1) constant'). Indices are 1-based to match
    beta_000k.nii numbering.
    """
    M = loadmat(str(spmMatPath), struct_as_record=False, squeeze_me=True)
    SPM = M["SPM"]
    names = SPM.xX.name
    if isinstance(names, str):
        names = [names]
    names = [str(n) for n in names]
    idx = [i + 1 for i, nm in enumerate(names)
           if constantNameToken.lower() in nm.lower()]
    return idx, [names[i - 1] for i in idx]


def load_baseline_image(firstLevelDir):
    """
    Average the session-constant beta images into one baseline volume.
    Returns (data3d, refImg) or (None, None) if unavailable.
    """
    firstLevelDir = Path(firstLevelDir)
    spmMat = firstLevelDir / "SPM.mat"
    if not spmMat.exists():
        return None, None
    try:
        idx, cnames = find_constant_betas(spmMat)
    except Exception as e:
        print(f"  Could not parse {spmMat}: {e}")
        return None, None
    if not idx:
        print(f"  No constant columns found in {spmMat}")
        return None, None

    vols, refImg = [], None
    for k in idx:
        betaFile = firstLevelDir / f"beta_{k:04d}.nii"
        if not betaFile.exists():
            print(f"  Missing {betaFile}")
            continue
        img = nib.load(str(betaFile))
        if refImg is None:
            refImg = img
        vols.append(img.get_fdata(dtype=np.float32))
    if not vols:
        return None, None
    baseline = np.nanmean(np.stack(vols, axis=3), axis=3)
    print(f"  Baseline from {len(vols)} constant beta(s): {cnames}")
    return baseline, refImg


def extract_baseline_by_region(atlasImg, labels):
    """
    Per subject/pipeline, project the session-constant baseline onto the atlas.
    Grand-mean scales each baseline within the brain (nonzero) mask so values
    are comparable across pipelines on different intensity scales.
    """
    subjects = get_subjects()
    rows = []
    refForMaps = None
    sharedAtlasData = None

    for subj in subjects:
        imgs = {}
        for pipe, tmpl in firstLevelDirs.items():
            d = Path(str(tmpl).replace("{subj}", subj))
            base, refImg = load_baseline_image(d)
            if base is not None:
                imgs[pipe] = (base, refImg)

        if not all(p in imgs for p in PIPELINES):
            continue
        ref = imgs["SimpleSum"][1]
        if any(not grids_match(ref, imgs[p][1]) for p in PIPELINES):
            print(f"  {subj}: baseline grids differ between arms; skipping.")
            continue

        if sharedAtlasData is None:
            sharedAtlasData = resample_atlas_to_data(atlasImg, ref)
            refForMaps = ref

        for pipe, (base, _) in imgs.items():
            brain = np.isfinite(base) & (base != 0)
            gm = np.nanmean(base[brain])
            if np.isfinite(gm) and gm != 0:
                base = base * (GRAND_MEAN_TARGET / gm)
            for lab in sorted([int(x) for x in np.unique(sharedAtlasData) if int(x) > 0]):
                regionMask = (sharedAtlasData == lab) & brain
                if np.sum(regionMask) < minVoxelsPerRegion:
                    continue
                regionName = labels[lab] if lab < len(labels) else f"Region_{lab}"
                rows.append({
                    "subject": subj, "pipeline": pipe, "label_index": lab,
                    "region": regionName, "n_voxels": int(np.sum(regionMask)),
                    "baseline_mean": float(np.nanmean(base[regionMask])),
                })

    if not rows:
        print("No baseline data extracted (check firstLevelDirs paths).")
        return None, None, None

    B = pd.DataFrame(rows)
    B.to_csv(outResults / "HarvardOxford_Baseline_byRegion_long.csv", index=False)

    # Paired summary with the three contrasts
    wide = B.pivot_table(index=["label_index", "region"], columns="pipeline",
                         values="baseline_mean", aggfunc="mean").reset_index()
    for (clab, hi, lo) in CONTRASTS:
        if hi in wide.columns and lo in wide.columns:
            wide[f"delta_baseline_{clab}"] = wide[hi] - wide[lo]
    wide.to_csv(outResults / "HarvardOxford_Baseline_byRegion_summary.csv", index=False)
    print("Saved baseline tables (3-way).")
    return B, wide, (refForMaps, sharedAtlasData)


# =============================================================================
# PAIRED REGIONAL COMPARISONS (timeseries)
# =============================================================================

def make_paired_tables(longTable):
    idCols = ["subject", "run", "atlas", "label_index", "region"]
    metrics = ["mean_intensity", "temporal_sd", "cv", "mean_tSNR",
               "median_tSNR", "regional_dvars", "robust_intensity_range"]
    wide = longTable.pivot_table(index=idCols, columns="pipeline",
                                 values=metrics, aggfunc="first")
    wide.columns = [f"{m}_{p}" for m, p in wide.columns]
    wide = wide.reset_index()
    for m in metrics:
        for (lab, hi, lo) in CONTRASTS:
            a, b = f"{m}_{lo}", f"{m}_{hi}"
            if a in wide.columns and b in wide.columns:
                wide[f"delta_{m}_{lab}"] = wide[b] - wide[a]
                wide[f"pct_{m}_{lab}"] = 100 * (wide[b] - wide[a]) / wide[a].replace(0, np.nan)
    wide.to_csv(outResults / "HarvardOxford_TimeseriesQC_byRegion_byRun_wide.csv", index=False)

    def paired(x, y):
        ok = np.isfinite(x) & np.isfinite(y)
        x, y = x[ok], y[ok]
        d = y - x
        if len(d) < 3:
            return dict(t=np.nan, p=np.nan, w=np.nan, dz=np.nan,
                        mean_lo=np.nanmean(x), mean_hi=np.nanmean(y),
                        mean_d=np.nanmean(d), med_d=np.nanmedian(d), pct=np.nan)
        tval, pval = stats.ttest_rel(y, x)
        try:
            pW = stats.wilcoxon(y, x).pvalue
        except Exception:
            pW = np.nan
        return dict(t=tval, p=pval, w=pW, dz=np.nanmean(d) / np.nanstd(d, ddof=1),
                    mean_lo=np.nanmean(x), mean_hi=np.nanmean(y),
                    mean_d=np.nanmean(d), med_d=np.nanmedian(d),
                    pct=100 * np.nanmean(d) / np.nanmean(x) if np.nanmean(x) else np.nan)

    rows = []
    for (lab, region), G in wide.groupby(["label_index", "region"]):
        row = {"atlas": atlasName, "label_index": lab, "region": region, "n_pairs": len(G)}
        for m in metrics:
            # per-arm means
            for p in PIPELINES:
                col = f"{m}_{p}"
                if col in G.columns:
                    row[f"mean_{m}_{p}"] = np.nanmean(G[col].astype(float).values)
            # each contrast
            for (clab, hi, lo) in CONTRASTS:
                a, b = f"{m}_{lo}", f"{m}_{hi}"
                if a not in G.columns or b not in G.columns:
                    continue
                r = paired(G[a].astype(float).values, G[b].astype(float).values)
                row[f"mean_delta_{m}_{clab}"] = r["mean_d"]
                row[f"median_delta_{m}_{clab}"] = r["med_d"]
                row[f"pct_change_{m}_{clab}"] = r["pct"]
                row[f"paired_t_{m}_{clab}"] = r["t"]
                row[f"paired_p_{m}_{clab}"] = r["p"]
                row[f"wilcoxon_p_{m}_{clab}"] = r["w"]
                row[f"cohens_dz_{m}_{clab}"] = r["dz"]
                # legacy column names map to the TOTAL contrast (SimpleSum->Tedana)
                if clab == "total":
                    row[f"mean_delta_{m}"] = r["mean_d"]
                    row[f"median_delta_{m}"] = r["med_d"]
                    row[f"paired_t_{m}"] = r["t"]
                    row[f"paired_p_{m}"] = r["p"]
                    row[f"wilcoxon_p_{m}"] = r["w"]
                    row[f"cohens_dz_{m}"] = r["dz"]
        rows.append(row)
    summary = pd.DataFrame(rows)
    summary.to_csv(outResults / "HarvardOxford_TimeseriesQC_byRegion_summary.csv", index=False)
    print("Saved summary table (3-way: combination, denoising, total).")
    return wide, summary


# =============================================================================
# MAPS / FIGURES
# =============================================================================

def write_atlas_value_map(summaryTable, refImg, atlasData, valueColumn, outFile):
    outData = np.zeros(atlasData.shape, dtype=np.float32)
    valueDict = dict(zip(summaryTable["label_index"].astype(int),
                         summaryTable[valueColumn].astype(float)))
    for lab, val in valueDict.items():
        if np.isfinite(val):
            outData[atlasData == lab] = val
    nib.save(nib.Nifti1Image(outData, refImg.affine, refImg.header), str(outFile))
    print(f"Saved atlas-valued NIfTI: {outFile}")


def plot_atlas_map(niftiFile, titleText, outName, cmapName="RdBu_r", symmetric=True):
    img = nib.load(str(niftiFile))
    vals = img.get_fdata()
    vals = vals[np.isfinite(vals) & (vals != 0)]
    if vals.size == 0:
        print(f"No nonzero values to plot: {niftiFile}")
        return
    vmax = np.nanpercentile(np.abs(vals), 98) if symmetric else None
    if symmetric and (not np.isfinite(vmax) or vmax == 0):
        vmax = np.nanmax(np.abs(vals))
    display = plotting.plot_stat_map(str(niftiFile), title=titleText,
                                     display_mode="ortho", cmap=cmapName,
                                     symmetric_cbar=symmetric, vmax=vmax,
                                     colorbar=True, black_bg=False)
    png = outFigures / f"{outName}.png"
    display.savefig(str(png), dpi=DPI)
    try:
        display.savefig(str(outFigures / f"{outName}.pdf"))
    except Exception:
        pass
    display.close()
    print(f"Saved brain plot: {png}")


def make_metric_barplot(summary, metric, prettyName, sortByAbs=False):
    deltaCol = f"mean_delta_{metric}"
    if deltaCol not in summary.columns:
        return
    S = summary.copy()
    if sortByAbs:
        S["sortValue"] = np.abs(S[deltaCol])
        S = S.sort_values("sortValue", ascending=False)
    else:
        S = S.sort_values(deltaCol, ascending=False)
    top = S.head(topN).iloc[::-1]
    fig, ax = plt.subplots(figsize=(8.5, max(5, 0.30 * len(top))))
    ax.barh(top["region"], top[deltaCol])
    ax.axvline(0, color="black", linestyle="--", linewidth=0.8)
    ax.set_xlabel(f"Mean delta {prettyName}: Tedana - SimpleSum")
    ax.set_title(f"Top {topN} Harvard-Oxford regions: {prettyName}")
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    fig.tight_layout()
    save_figure(fig, f"HarvardOxford_{metric}_TopRegions")


def make_all_maps_and_figures(summary, refImg, atlasData):
    pretty = {"mean_tSNR": "tSNR", "cv": "coefficient of variation",
              "mean_intensity": "mean intensity"}
    for metric in mapMetrics:
        deltaCol = f"mean_delta_{metric}"
        if deltaCol not in summary.columns:
            continue
        mapFile = outResults / f"HarvardOxford_Delta_{metric}_TedanaMinusSimpleSum.nii.gz"
        write_atlas_value_map(summary, refImg, atlasData, deltaCol, mapFile)
        plot_atlas_map(mapFile, f"HO delta {pretty.get(metric, metric)}: Tedana - SimpleSum",
                       f"HarvardOxford_Delta_{metric}_TedanaMinusSimpleSum",
                       cmapName=diffCmap, symmetric=True)
        make_metric_barplot(summary, metric, pretty.get(metric, metric),
                            sortByAbs=(metric != "mean_tSNR"))


# =============================================================================
# RUN
# =============================================================================

print("\n=== Harvard-Oxford atlas timeseries QC + baseline ===")
print(f"Brain root:  {brainRoot}")
print(f"Excluded:    {excludeSubjects}")

atlasImg, labels = load_harvard_oxford()

# ---- timeseries QC ----
longTable, refImg, atlasData = extract_all_region_metrics(atlasImg, labels)
wideTable, summaryTable = make_paired_tables(longTable)
make_all_maps_and_figures(summaryTable, refImg, atlasData)

# ---- SPM baseline (session-constant beta) ----
print("\n=== SPM baseline (session-constant beta) projection ===")
baseLong, baseSummary, baseRef = extract_baseline_by_region(atlasImg, labels)
if baseSummary is not None and baseRef is not None and baseRef[0] is not None:
    refForMaps, baseAtlasData = baseRef
    if "delta_baseline_TedanaMinusSimpleSum" in baseSummary.columns:
        bmap = outResults / "HarvardOxford_Delta_baseline_TedanaMinusSimpleSum.nii.gz"
        write_atlas_value_map(baseSummary, refForMaps, baseAtlasData,
                              "delta_baseline_TedanaMinusSimpleSum", bmap)
        plot_atlas_map(bmap, "HO delta baseline (Sn constant): Tedana - SimpleSum",
                       "HarvardOxford_Delta_baseline_TedanaMinusSimpleSum",
                       cmapName=diffCmap, symmetric=True)
        # also map each pipeline's baseline on its own (within-pipeline structure)
        for pipe in ["SimpleSum", "Tedana"]:
            if pipe in baseSummary.columns:
                tmp = baseSummary[["label_index", pipe]].rename(columns={pipe: "val"})
                pmap = outResults / f"HarvardOxford_Baseline_{pipe}.nii.gz"
                write_atlas_value_map(tmp, refForMaps, baseAtlasData, "val", pmap)
                plot_atlas_map(pmap, f"HO baseline (Sn constant): {pipe}",
                               f"HarvardOxford_Baseline_{pipe}",
                               cmapName="viridis", symmetric=False)

print("\nDONE.")
print(f"Results: {outResults}")
print(f"Figures: {outFigures}")