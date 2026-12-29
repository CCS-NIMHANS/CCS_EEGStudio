"""Build the bundled true fsaverage 3-shell BEM (oct6, standard_1005, DK68) leadfield."""
import gzip
import json
import os
import sys
from pathlib import Path

import mne
import numpy as np


def generate(out_path: Path, roi_order: list[str] | None = None) -> None:
    fs_dir = mne.datasets.fetch_fsaverage(verbose=False)
    subjects_dir = os.path.dirname(fs_dir)
    fname_bem = os.path.join(fs_dir, "bem", "fsaverage-5120-5120-5120-bem-sol.fif")

    print("Setting up fsaverage oct6 source space (8196 sources)...")
    src_setup = mne.setup_source_space(
        "fsaverage", spacing="oct6", add_dist=False, subjects_dir=subjects_dir, verbose=False
    )

    montage = mne.channels.make_standard_montage("standard_1005")
    info = mne.create_info(ch_names=montage.ch_names, sfreq=1000.0, ch_types="eeg")
    info.set_montage(montage)

    print("Computing fsaverage 3-shell BEM forward solution (fixed=True, mindist=5.0)...")
    fwd = mne.make_forward_solution(
        info,
        trans="fsaverage",
        src=src_setup,
        bem=fname_bem,
        eeg=True,
        mindist=5.0,
        n_jobs=4,
        verbose=False,
    )
    fwd_fixed = mne.convert_forward_solution(
        fwd, surf_ori=True, force_fixed=True, use_cps=True, verbose=False
    )

    leadfield = fwd_fixed["sol"]["data"]
    valid_channels = list(fwd_fixed["info"]["ch_names"])
    print(f"Computed leadfield shape: {leadfield.shape} ({len(valid_channels)} channels)")

    roi_labels = mne.read_labels_from_annot(
        "fsaverage", "aparc", "both", subjects_dir=subjects_dir, verbose=False
    )
    roi_labels = [lbl for lbl in roi_labels if "unknown" not in lbl.name.lower()]
    if roi_order:
        by_name = {lbl.name: lbl for lbl in roi_labels}
        missing = [n for n in roi_order if n not in by_name]
        if missing:
            raise RuntimeError(f"Missing ROI labels: {missing}")
        roi_labels = [by_name[n] for n in roi_order]

    # Map vertices kept AFTER mindist exclusion to forward-solution column indices.
    src_fwd = fwd_fixed["src"]
    lh_vertno = src_fwd[0]["vertno"]
    rh_vertno = src_fwd[1]["vertno"]
    lh_map = {int(v): i for i, v in enumerate(lh_vertno)}
    rh_map = {int(v): i + len(lh_vertno) for i, v in enumerate(rh_vertno)}
    assert len(lh_vertno) + len(rh_vertno) == leadfield.shape[1]

    rois_data = []
    for lbl in roi_labels:
        mapping = lh_map if lbl.hemi == "lh" else rh_map
        active_indices = [mapping[int(v)] for v in lbl.vertices if int(v) in mapping]
        rois_data.append({"name": lbl.name, "indices": active_indices})

    out_data = {
        "channels": valid_channels,
        "leadfield": np.round(leadfield, 6).tolist(),
        "rois": rois_data,
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(out_path, "wt", encoding="utf-8", compresslevel=9) as fh:
        json.dump(out_data, fh, separators=(",", ":"))
    print(
        f"Saved {out_path} ({out_path.stat().st_size / 1e6:.2f} MB), "
        f"{len(valid_channels)} ch, {leadfield.shape[1]} sources, {len(rois_data)} ROIs"
    )


if __name__ == "__main__":
    default_out = Path(__file__).resolve().parents[1] / "bridge/vendor/ccs_algorithm/src/resources/fsaverage_1005_roi.json.gz"
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else default_out
    order = json.load(open(sys.argv[2]))["roi_names"] if len(sys.argv) > 2 else None
    generate(out, order)
