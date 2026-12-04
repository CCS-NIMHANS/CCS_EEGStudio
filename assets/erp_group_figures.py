"""Participant-weighted ERP and statistical publication figures.

No statistical significance is inferred from grand averages. Repeated recordings
within the same participant/cell are averaged before between-participant SEM.
Time grids must match; incompatible records are reported rather than resampled.
"""
import concurrent.futures
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import traceback
import numpy as np
import matplotlib

matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.patches import Arc, Circle
from scipy.interpolate import RBFInterpolator
from scipy import stats
from group_stats import (
    ELECTRODE_COORDS_2D,
    check_topoplot_suitability,
    normalize_channel_name,
)


_active_engine = None
_DEFAULT_PALETTE = [
    '#0072B2',
    '#D55E00',
    '#009E73',
    '#CC79A7',
    '#B45309',
    '#6D28D9',
    '#0284C7',
    '#334155',
]


def stop_engine(_signal, _frame):
    if _active_engine is not None:
        _active_engine.terminate()
        try:
            _active_engine.wait(timeout=3)
        except subprocess.TimeoutExpired:
            _active_engine.kill()
    raise SystemExit(143)


def run_engine(engine, path):
    global _active_engine
    _active_engine = subprocess.Popen(
        [engine, str(path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        stdout, stderr = _active_engine.communicate()
        if _active_engine.returncode:
            raise ValueError(stderr[-4000:])
        return json.loads(stdout)
    finally:
        _active_engine = None


def participant(value):
    return re.sub(r'(?i)(?:_?SESSION|_?SES[-_]?)[0-9]+.*$', '', str(value))


def _discover_ccserp_paths(options):
    folder = Path(options['folder'])
    paths = sorted(folder.glob('*_erp_results.ccserp'))
    if not paths and options.get('mode') != 'remeasure_table':
        paths = sorted((folder / 'Details' / 'Recordings').glob('*_erp_results.ccserp'))
    if not paths:
        paths = sorted(folder.glob('*.ccserp'))
    if not paths and (folder / 'erp_results.json').exists():
        paths = [folder / 'erp_results.json']
    metadata = options.get('metadata', [])
    subjects = {str(row.get('subjid', '')) for row in metadata if row.get('subjid')}
    if subjects:
        selected = [
            path
            for path in paths
            if any(path.stem.startswith(value + '_') for value in subjects)
        ]
        if selected:
            paths = selected
    return paths


def _parse_ccserp_compact(path_str):
    path = Path(path_str)
    with path.open('rb') as stream:
        payload = json.load(stream)
    out = []
    for record in payload.get('files', []):
        ch_conds = {}
        for cname, arr in (record.get('channel_conditions') or {}).items():
            if arr is not None:
                ch_conds[str(cname)] = np.asarray(arr, dtype=np.float32)
        out.append(
            {
                'path': record.get('path'),
                'task': record.get('task'),
                'subject': record.get('subject'),
                'labels': list(record.get('labels') or []),
                'times': np.asarray(record.get('times') or [], dtype=np.float32),
                'channel_conditions': ch_conds,
            }
        )
    return out


def _cache_dir():
    return Path(tempfile.gettempdir()) / 'ccs_erp_group_cache'


def _path_basename(value):
    s = str(value or '').replace('\\', '/').strip()
    return s.rsplit('/', 1)[-1].lower() if s else ''


def _match_record_rows(rec, by_path, by_base, by_subj):
    rec_path = str(rec.get('path', '') or '')
    p_rows = by_path.get(rec_path, [])
    if p_rows:
        return p_rows
    b_rows = by_base.get(_path_basename(rec_path), [])
    if b_rows:
        return b_rows
    return by_subj.get(str(rec.get('subject', '') or ''), [])


def _load_compact_records(options):
    """Loads compact (labels, times, channel_conditions) records using a fast
    system-temp .npz binary cache keyed on file names, sizes, and mtimes."""
    paths = _discover_ccserp_paths(options)
    if not paths:
        return []
    metadata = options.get('metadata', [])
    sig_items = []
    for p in paths:
        try:
            st = p.stat()
            sig_items.append([p.name, st.st_size, st.st_mtime_ns])
        except OSError:
            sig_items.append([p.name, 0, 0])
    sig_raw = json.dumps(
        {'folder': str(Path(options['folder']).resolve()), 'files': sig_items},
        separators=(',', ':'),
    ).encode('utf-8')
    digest = hashlib.sha256(sig_raw).hexdigest()[:24]
    cdir = _cache_dir()
    cdir.mkdir(parents=True, exist_ok=True)
    npz_path = cdir / f'{digest}.npz'
    idx_path = cdir / f'{digest}.json'

    records_list = None
    if npz_path.is_file() and idx_path.is_file():
        try:
            index = json.loads(idx_path.read_text(encoding='utf-8'))
            with np.load(npz_path, allow_pickle=False) as zf:
                records_list = []
                for entry in index:
                    ch_conds = {}
                    for cname, arr_key in entry['cond_keys'].items():
                        ch_conds[cname] = zf[arr_key]
                    records_list.append(
                        {
                            'path': entry['path'],
                            'task': entry['task'],
                            'subject': entry['subject'],
                            'labels': entry['labels'],
                            'times': zf[entry['times_key']],
                            'channel_conditions': ch_conds,
                        }
                    )
        except Exception:
            records_list = None

    if records_list is None:
        path_strs = [str(p) for p in paths]
        parsed_groups = None
        if len(path_strs) >= 8:
            try:
                workers = min(8, os.cpu_count() or 4)
                with concurrent.futures.ProcessPoolExecutor(
                    max_workers=workers
                ) as pool:
                    parsed_groups = list(
                        pool.map(_parse_ccserp_compact, path_strs, chunksize=8)
                    )
            except Exception:
                parsed_groups = None
        if parsed_groups is None:
            parsed_groups = [_parse_ccserp_compact(ps) for ps in path_strs]

        seen = set()
        records_list = []
        arrays = {}
        index = []
        rec_i = 0
        for grp in parsed_groups:
            for rec in grp:
                identity = (rec['path'], rec['task'], rec['subject'])
                if identity in seen:
                    continue
                seen.add(identity)
                records_list.append(rec)
                tkey = f't_{rec_i}'
                arrays[tkey] = rec['times']
                ckeys = {}
                for ci, (cname, arr) in enumerate(rec['channel_conditions'].items()):
                    akey = f'c_{rec_i}_{ci}'
                    arrays[akey] = arr
                    ckeys[cname] = akey
                index.append(
                    {
                        'path': rec['path'],
                        'task': rec['task'],
                        'subject': rec['subject'],
                        'labels': rec['labels'],
                        'times_key': tkey,
                        'cond_keys': ckeys,
                    }
                )
                rec_i += 1
        try:
            np.savez(npz_path, **arrays)
            idx_path.write_text(json.dumps(index), encoding='utf-8')
        except Exception:
            pass

    by_path = {}
    by_base = {}
    by_subj = {}
    for row in metadata:
        fn = str(row.get('filename', ''))
        sj = str(row.get('subjid', ''))
        if fn:
            by_path.setdefault(fn, []).append(row)
            base = _path_basename(fn)
            if base:
                by_base.setdefault(base, []).append(row)
        if sj:
            by_subj.setdefault(sj, []).append(row)

    matched = []
    seen_out = set()
    for rec in records_list:
        identity = (rec.get('path'), rec.get('task'), rec.get('subject'))
        if identity in seen_out:
            continue
        seen_out.add(identity)
        rows_for_rec = _match_record_rows(rec, by_path, by_base, by_subj)
        if not rows_for_rec:
            continue
        matched.append((rec, rows_for_rec))
    return matched


def read_records(options):
    paths = _discover_ccserp_paths(options)
    metadata = options.get('metadata', [])
    by_path = {}
    by_base = {}
    by_subj = {}
    for row in metadata:
        fn = str(row.get('filename', ''))
        sj = str(row.get('subjid', ''))
        if fn:
            by_path.setdefault(fn, []).append(row)
            base = _path_basename(fn)
            if base:
                by_base.setdefault(base, []).append(row)
        if sj:
            by_subj.setdefault(sj, []).append(row)
    seen = set()
    for path in paths:
        with path.open(encoding='utf-8') as stream:
            payload = json.load(stream)
        for record in payload.get('files', []):
            identity = (record.get('path'), record.get('task'), record.get('subject'))
            if identity in seen:
                continue
            seen.add(identity)
            matches = _match_record_rows(record, by_path, by_base, by_subj)
            if not matches:
                continue  # Never guess cohort membership from directory order.
            yield record, matches


def _resolve_color(palette, key, index):
    color = palette.get(key, _DEFAULT_PALETTE[index % len(_DEFAULT_PALETTE)])
    if isinstance(color, int):
        return f'#{color & 0xffffff:06x}'
    return str(color)


def _draw_unfold_topo(
    ax,
    xy,
    z,
    interp_weights,
    xx,
    yy,
    head_mask,
    radius,
    cmap,
    limit,
    smooth=False,
):
    """Draws a crisp UnfoldMakie / MNE-style filled-contour scalp topography."""
    zz_flat = interp_weights @ z
    zz = zz_flat.reshape(xx.shape)
    zz = np.ma.masked_where(head_mask, zz)
    levels = np.linspace(-limit, limit, 257 if smooth else 13)
    clip_circle = Circle((0, 0), radius, transform=ax.transData)
    cf = ax.contourf(
        xx,
        yy,
        zz,
        levels=levels,
        cmap=cmap,
        extend='both',
    )
    for col in getattr(cf, 'collections', []):
        col.set_clip_path(clip_circle)
    if not smooth:
        cs = ax.contour(
            xx,
            yy,
            zz,
            levels=levels,
            colors='white',
            linestyles=':',
            linewidths=0.7,
            alpha=0.85,
        )
        for col in getattr(cs, 'collections', []):
            col.set_clip_path(clip_circle)

    # Head outline, nose, and ears
    ax.add_patch(
        Circle((0, 0), radius, fill=False, color='#0F172A', linewidth=1.35, zorder=10)
    )
    ax.plot(
        [-0.085 * radius, 0, 0.085 * radius],
        [radius * 0.995, 1.13 * radius, radius * 0.995],
        color='#0F172A',
        linewidth=1.35,
        solid_capstyle='round',
        zorder=10,
    )
    ear_w = 0.075 * radius
    ear_h = 0.28 * radius
    ax.add_patch(
        Arc(
            (-radius * 0.99, 0.0),
            ear_w * 2,
            ear_h,
            angle=0,
            theta1=90,
            theta2=270,
            color='#0F172A',
            linewidth=1.25,
            zorder=10,
        )
    )
    ax.add_patch(
        Arc(
            (radius * 0.99, 0.0),
            ear_w * 2,
            ear_h,
            angle=0,
            theta1=270,
            theta2=90,
            color='#0F172A',
            linewidth=1.25,
            zorder=10,
        )
    )
    # Hollow white-filled electrode dots
    ax.scatter(
        xy[:, 0],
        xy[:, 1],
        s=13,
        facecolors='white',
        edgecolors='#1E293B',
        linewidths=0.75,
        zorder=11,
    )
    ax.set_xlim(-radius * 1.16, radius * 1.16)
    ax.set_ylim(-radius * 1.10, radius * 1.20)
    ax.set_aspect('equal')
    ax.set_xticks([])
    ax.set_yticks([])
    for sp in ax.spines.values():
        sp.set_visible(False)
    return cf


def _render_stats_plot(options):
    output = Path(options['output_dir'])
    output.mkdir(parents=True, exist_ok=True)
    payload = options.get('stats_payload', {})
    metric_label = payload.get('metric_label', 'ERP Metric')
    model_summary = payload.get('model_summary', '')
    contrast_summary = payload.get('contrast_summary', '')
    plot_type = payload.get('plot_type', 'boxplot')
    use_sem = bool(payload.get('use_sem', True))
    x_factor = payload.get('x_factor')
    series_factor = payload.get('series_factor')
    facet_col_factor = payload.get('facet_col_factor')
    facet_row_factor = payload.get('facet_row_factor')
    factor_labels = payload.get('factor_labels', {})
    level_labels = payload.get('level_labels', {})
    series_colors = payload.get('series_colors', {})
    factor_levels = payload.get('factor_levels', {})
    cell_descriptives = payload.get('cell_descriptives', {})
    brackets_by_panel = payload.get('brackets_by_panel', {})

    def f_label(f):
        return 'None' if not f else factor_labels.get(f, f)

    def l_label(f, val):
        return level_labels.get(f, {}).get(val, val) if f else val

    x_levels = factor_levels.get(x_factor, ['All']) if x_factor else ['All']
    series_levels = (
        factor_levels.get(series_factor, ['All']) if series_factor else ['All']
    )
    col_levels = (
        factor_levels.get(facet_col_factor, ['All'])
        if facet_col_factor
        else ['All']
    )
    row_levels = (
        factor_levels.get(facet_row_factor, ['All'])
        if facet_row_factor
        else ['All']
    )

    def cell_vals(row_v, col_v, ser_v, x_v):
        matched = []
        for k, desc in cell_descriptives.items():
            parts = {}
            for seg in str(k).split('|'):
                if '=' in seg:
                    kk, vv = seg.split('=', 1)
                    parts[kk] = vv
            if x_factor and parts.get(x_factor) != x_v:
                continue
            if series_factor and ser_v is not None and parts.get(series_factor) != ser_v:
                continue
            if facet_col_factor and col_v is not None and parts.get(facet_col_factor) != col_v:
                continue
            if facet_row_factor and row_v is not None and parts.get(facet_row_factor) != row_v:
                continue
            vals = desc.get('values') or []
            matched.extend(float(v) for v in vals)
        return np.asarray(sorted(matched), dtype=float)

    font_size = float(options.get('font_size', 10))
    plt.rcParams.update(
        {
            'font.size': font_size,
            'svg.fonttype': 'none',
            'pdf.fonttype': 42,
        }
    )

    nrows = max(1, len(row_levels))
    ncols = max(1, len(col_levels))
    max_n_b = max(
        (
            len(brackets_by_panel.get(f'{r}|{c}', []))
            for r in row_levels
            for c in col_levels
        ),
        default=0,
    )
    width = float(
        options.get('width') or max(6.5, ncols * max(3.6, 0.9 * len(x_levels) + 1.8))
    )
    base_panel_h = 3.8 + 0.30 * max_n_b
    height = float(options.get('height') or max(4.4, nrows * base_panel_h + 1.35))
    fig, axes = plt.subplots(
        nrows,
        ncols,
        squeeze=False,
        sharey=True,
        figsize=(width, height),
        layout='constrained',
    )

    all_vals = []
    for r in row_levels:
        for c in col_levels:
            for s in series_levels:
                for x in x_levels:
                    arr = cell_vals(
                        r if facet_row_factor else None,
                        c if facet_col_factor else None,
                        s if series_factor else None,
                        x,
                    )
                    if arr.size:
                        all_vals.append(arr)
    if all_vals:
        cat = np.concatenate(all_vals)
        ymin, ymax = float(np.min(cat)), float(np.max(cat))
        span = max(1e-6, ymax - ymin)
        ymin -= span * 0.12
        ymax += span * 0.12
    else:
        ymin, ymax = 0.0, 10.0

    span = max(1e-6, ymax - ymin)
    bracket_step = span * 0.095
    top_lim = ymax + (max_n_b + 0.95) * bracket_step if max_n_b > 0 else ymax

    n_s = len(series_levels)
    rng = np.random.default_rng(42)

    for ri, r in enumerate(row_levels):
        for ci, c in enumerate(col_levels):
            ax = axes[ri, ci]
            panel_brackets = brackets_by_panel.get(f'{r}|{c}', [])
            n_b = len(panel_brackets)

            for si, s in enumerate(series_levels):
                col = _resolve_color(series_colors, s, si)
                xs_pos = []
                means = []
                errs = []
                for xi, x in enumerate(x_levels):
                    arr = cell_vals(
                        r if facet_row_factor else None,
                        c if facet_col_factor else None,
                        s if series_factor else None,
                        x,
                    )
                    if plot_type == 'line':
                        offset = (si - (n_s - 1) / 2.0) * 0.06 if n_s > 1 else 0.0
                    else:
                        offset = (
                            (si - (n_s - 1) / 2.0) * (0.72 / max(1, n_s))
                            if n_s > 1
                            else 0.0
                        )
                    xpos = xi + offset
                    if arr.size == 0:
                        continue
                    m = float(np.mean(arr))
                    sd = float(np.std(arr, ddof=1)) if arr.size > 1 else 0.0
                    err = sd / np.sqrt(arr.size) if use_sem else sd
                    xs_pos.append(xpos)
                    means.append(m)
                    errs.append(err)

                    if plot_type == 'bar':
                        bw = 0.62 / max(1, n_s)
                        ax.bar(
                            xpos,
                            m,
                            width=bw,
                            color=col,
                            alpha=0.72,
                            edgecolor=col,
                            linewidth=1.0,
                            zorder=3,
                        )
                        ax.errorbar(
                            xpos,
                            m,
                            yerr=err,
                            fmt='none',
                            ecolor='#334155',
                            elinewidth=1.2,
                            capsize=3,
                            zorder=4,
                        )
                    elif plot_type == 'boxplot':
                        bw = 0.58 / max(1, n_s)
                        bp = ax.boxplot(
                            [arr],
                            positions=[xpos],
                            widths=bw,
                            patch_artist=True,
                            showfliers=False,
                            zorder=3,
                        )
                        for box in bp['boxes']:
                            box.set_facecolor(col)
                            box.set_alpha(0.28)
                            box.set_edgecolor(col)
                            box.set_linewidth(1.3)
                        for med in bp['medians']:
                            med.set_color('#0F172A')
                            med.set_linewidth(1.8)
                        for wk in bp['whiskers'] + bp['caps']:
                            wk.set_color(col)
                            wk.set_linewidth(1.1)
                        jitter = rng.uniform(-bw * 0.3, bw * 0.3, size=arr.size)
                        ax.scatter(
                            xpos + jitter,
                            arr,
                            s=12,
                            color=col,
                            alpha=0.45,
                            edgecolors='none',
                            zorder=2,
                        )

                if plot_type == 'line' and xs_pos:
                    ax.errorbar(
                        xs_pos,
                        means,
                        yerr=errs,
                        color=col,
                        marker='o',
                        markersize=5.5,
                        linewidth=2.0,
                        capsize=3,
                        zorder=4,
                    )

            ax.set_ylim(ymin, top_lim)

            def bracket_x(xi, si):
                if plot_type == 'line':
                    return xi + ((si - (n_s - 1) / 2.0) * 0.06 if n_s > 1 else 0.0)
                return xi + (
                    (si - (n_s - 1) / 2.0) * (0.72 / max(1, n_s))
                    if n_s > 1
                    else 0.0
                )

            for bi, b in enumerate(panel_brackets):
                xa = bracket_x(int(b['x_a']), int(b['series_a']))
                xb = bracket_x(int(b['x_b']), int(b['series_b']))
                lx, rx = min(xa, xb), max(xa, xb)
                if b['series_a'] != b['series_b'] and (rx - lx) < 0.14:
                    mid = 0.5 * (lx + rx)
                    lx, rx = mid - 0.07, mid + 0.07
                by = ymax + (n_b - 1 - bi) * bracket_step + span * 0.025
                bcol = (
                    '#B45309'
                    if b['series_a'] != b['series_b']
                    else _resolve_color(
                        series_colors,
                        series_levels[int(b['series_a']) % n_s],
                        int(b['series_a']),
                    )
                )
                ax.plot(
                    [lx, lx, rx, rx],
                    [by - span * 0.016, by, by, by - span * 0.016],
                    color=bcol,
                    linewidth=1.2,
                    clip_on=True,
                    zorder=5,
                )
                ax.text(
                    0.5 * (lx + rx),
                    by + span * 0.010,
                    b['label'],
                    ha='center',
                    va='bottom',
                    fontsize=max(7.5, font_size - 1.5),
                    fontweight='bold',
                    color=bcol,
                    clip_on=True,
                )

            ax.axhline(0, color='#94A3B8', linewidth=0.8, zorder=1)
            ax.grid(axis='y', color='#E2E8F0', linewidth=0.7, zorder=0)
            ax.spines[['top', 'right']].set_visible(False)
            ax.set_xticks(range(len(x_levels)))
            ax.set_xticklabels([l_label(x_factor, x) for x in x_levels])
            ax.set_xlim(-0.55, len(x_levels) - 0.45)

            title_parts = []
            if facet_row_factor:
                title_parts.append(
                    f'{f_label(facet_row_factor)}: {l_label(facet_row_factor, r)}'
                )
            if facet_col_factor:
                title_parts.append(
                    f'{f_label(facet_col_factor)}: {l_label(facet_col_factor, c)}'
                )
            if title_parts:
                ax.set_title(
                    ' · '.join(title_parts), fontsize=font_size, fontweight='bold'
                )
            if ci == 0:
                ax.set_ylabel(metric_label)

    if series_factor and series_levels:
        handles = [
            Line2D(
                [0],
                [0],
                color=_resolve_color(series_colors, s, si),
                marker='o' if plot_type == 'line' else 's',
                linestyle='-' if plot_type == 'line' else 'None',
                markersize=7,
                linewidth=2,
                label=l_label(series_factor, s),
            )
            for si, s in enumerate(series_levels)
        ]
        fig.legend(
            handles=handles,
            loc='upper center',
            ncol=min(len(handles), 6),
            frameon=False,
            fontsize=font_size,
            bbox_to_anchor=(0.5, 0.945),
        )
        fig.get_layout_engine().set(rect=(0.0, 0.04, 1.0, 0.87))
    else:
        fig.get_layout_engine().set(rect=(0.0, 0.04, 1.0, 0.92))

    suptitle = metric_label
    if model_summary:
        suptitle = f'{metric_label} — {model_summary}'
    fig.suptitle(suptitle, fontsize=font_size + 1, fontweight='bold', y=0.99)
    if contrast_summary:
        fig.text(
            0.5,
            0.01,
            contrast_summary,
            ha='center',
            va='bottom',
            fontsize=max(7.5, font_size - 2),
            color='#475569',
        )

    stem_str = options.get('output_stem')
    stem = Path(stem_str) if stem_str else (output / 'GroupStats_publication')
    paths = []
    dpi = int(options.get('dpi', 300))
    for suffix in ['png', 'svg', 'pdf']:
        path = stem.with_suffix('.' + suffix)
        fig.savefig(path, dpi=dpi, facecolor='white', bbox_inches='tight')
        paths.append(str(path))
    plt.close(fig)
    stem.with_suffix('.json').write_text(
        json.dumps(options, indent=2), encoding='utf-8'
    )
    return dict(paths=paths, warnings=[], n_matched_files=0)


def _remeasure_table(records, options, output, metadata_allowed):
    """Re-measures ROI waveforms over a new time window directly from cached .ccserp data."""
    raw_channels = [
        v.strip() for v in str(options.get('channels', 'Cz')).split(',') if v.strip()
    ]
    if not raw_channels:
        raw_channels = ['Cz']
    req_lower = [c.lower() for c in raw_channels]
    w0 = float(options.get('window_start', 300.0))
    w1 = float(options.get('window_end', 600.0))
    lo, hi = (w0, w1) if w0 <= w1 else (w1, w0)
    polarity = float(options.get('polarity', 1.0))
    trapz_fn = getattr(np, 'trapezoid', None) or np.trapz

    rows = []
    warnings = []
    seen_keys = set()
    for record, matches in records:
        times = np.asarray(record.get('times', []), dtype=float)
        if times.size == 0:
            continue
        if np.max(np.abs(times)) <= 10.0:
            times = times * 1000.0
        labels = [str(v) for v in (record.get('labels') or [])]
        labels_lower = [v.lower() for v in labels]
        ch_idx = [i for i, lbl in enumerate(labels_lower) if lbl in req_lower]
        if not ch_idx and labels:
            ch_idx = [0]
            warnings.append(
                f'{record.get("subject", record.get("path"))}: ROI {raw_channels} missing, used {labels[0]}'
            )
        if not ch_idx:
            continue
        mask = (times >= lo - 1e-6) & (times <= hi + 1e-6)
        if not np.any(mask):
            warnings.append(
                f'{record.get("subject", record.get("path"))}: no samples inside [{lo}, {hi}] ms'
            )
            continue
        t_win_ms = times[mask]
        t_win_s = t_win_ms / 1000.0
        ch_conds = record.get('channel_conditions') or {}

        for row in matches:
            if not metadata_allowed(row):
                continue
            cond = str(row.get('Condition', ''))
            if not cond or cond not in ch_conds:
                continue
            grid = np.asarray(ch_conds[cond], dtype=float)
            if grid.ndim != 2 or grid.shape[1] != times.size:
                continue
            valid_idx = [i for i in ch_idx if i < grid.shape[0]]
            if not valid_idx:
                continue
            row_key = (
                str(row.get('filename', '')),
                str(row.get('subjid', '')),
                cond,
            )
            if row_key in seen_keys:
                continue
            seen_keys.add(row_key)

            wave = np.mean(grid[valid_idx, :], axis=0)
            w_win = wave[mask]
            mean_val = float(np.mean(w_win))
            signed_auc = (
                float(trapz_fn(w_win, t_win_s)) if w_win.size >= 2 else 0.0
            )
            p_idx = int(np.argmax(w_win) if polarity >= 0 else np.argmin(w_win))
            peak_amp = float(w_win[p_idx])
            peak_lat_ms = float(t_win_ms[p_idx])
            if w_win.size >= 2:
                dts = np.diff(t_win_s)
                pos_auc = float(np.sum(0.5 * (np.maximum(w_win[:-1], 0) + np.maximum(w_win[1:], 0)) * dts))
                neg_auc = float(np.sum(0.5 * (np.maximum(-w_win[:-1], 0) + np.maximum(-w_win[1:], 0)) * dts))
            else:
                pos_auc = neg_auc = 0.0
            half_peak = 0.5 * peak_amp
            reached = np.where(w_win >= half_peak if polarity >= 0 else w_win <= half_peak)[0]
            frac_peak_ms = float(t_win_ms[reached[0]]) if reached.size else peak_lat_ms

            rect = np.maximum(w_win, 0.0) if polarity >= 0 else np.maximum(-w_win, 0.0)
            if float(np.max(rect)) <= 0.0:
                rect = np.abs(w_win)
            frac_lat_ms = peak_lat_ms
            if w_win.size >= 2:
                seg_areas = 0.5 * (rect[:-1] + rect[1:]) * np.diff(t_win_ms)
                cum = np.concatenate([[0.0], np.cumsum(seg_areas)])
                total_area = float(cum[-1])
                if total_area > 1e-12:
                    target = 0.5 * total_area
                    hit = int(np.searchsorted(cum, target, side='left'))
                    if hit <= 0:
                        frac_lat_ms = float(t_win_ms[0])
                    elif hit >= cum.size:
                        frac_lat_ms = float(t_win_ms[-1])
                    else:
                        c0, c1 = float(cum[hit - 1]), float(cum[hit])
                        frac = (target - c0) / max(1e-12, c1 - c0)
                        frac_lat_ms = float(
                            t_win_ms[hit - 1] + frac * (t_win_ms[hit] - t_win_ms[hit - 1])
                        )

            out_row = dict(row)
            if 'Chan' in out_row:
                out_row['Chan'] = '+'.join(raw_channels)
            if 'Epoch' in out_row:
                out_row['Epoch'] = f'{int(round(lo))}-{int(round(hi))} ms'
            if 'epoch_label' in out_row:
                out_row['epoch_label'] = f'{int(round(lo))}_{int(round(hi))}ms'
            out_row['mean_amplitude_ERP'] = f'{mean_val:.6f}'
            out_row['signed_auc_ERP'] = f'{signed_auc:.6f}'
            out_row['positive_auc_ERP'] = f'{pos_auc:.6f}'
            out_row['negative_auc_ERP'] = f'{neg_auc:.6f}'
            out_row['fractional_peak_latency_ms_ERP'] = f'{frac_peak_ms:.3f}'
            out_row['peak_amplitude_ERP'] = f'{peak_amp:.6f}'
            out_row['peak_latency_ms_ERP'] = f'{peak_lat_ms:.3f}'
            out_row['fractional_area_latency_ms_ERP'] = f'{frac_lat_ms:.3f}'
            rows.append(out_row)

    if not rows:
        raise ValueError(
            'No matching saved condition waveforms could be re-measured for the requested ROI and window.'
        )

    roi_slug = re.sub(r'[^A-Za-z0-9]+', '_', '_'.join(raw_channels)).strip('_') or 'ROI'
    csv_name = f'ERP_remeasured_{int(round(lo))}_{int(round(hi))}ms_{roi_slug}_group_input.csv'
    out_csv = output / csv_name
    with out_csv.open('w', newline='', encoding='utf-8') as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    return dict(
        csv=str(out_csv),
        n_records=len(rows),
        window_start=lo,
        window_end=hi,
        roi='+'.join(raw_channels),
        warnings=warnings[:25],
    )


def render(options):
    plot_style = options.get('plot_style', {})
    mode = options.get('mode', 'erp')
    if mode == 'stats_plot':
        return _render_stats_plot(options)

    output = Path(options['output_dir'])
    output.mkdir(parents=True, exist_ok=True)
    use_fast_cache = mode in ['erp', 'topo', 'remeasure_table']
    records = (
        _load_compact_records(options) if use_fast_cache else list(read_records(options))
    )
    if not records:
        raise ValueError(
            'No saved ERP results match the reviewed measurement rows. Choose the folder containing the matching .ccserp files.'
        )

    factor_labels = options.get('factor_labels', {})
    aliases = options.get('level_labels', {})
    label = lambda factor, value: aliases.get(factor, {}).get(value, value)
    excluded = options.get('excluded_levels', {})
    metadata_allowed = lambda row: all(
        str(row.get(f, '')) not in values for f, values in excluded.items()
    )
    series_factor = options.get('series_factor')
    facet_factor = options.get('facet_factor')
    row_factor = options.get('row_factor')
    # Condition is already an intrinsic axis of ERP/Topo figures — never duplicate it as a facet!
    if mode in ['erp', 'topo']:
        if facet_factor and facet_factor.lower() == 'condition':
            facet_factor = None
        if row_factor and row_factor.lower() == 'condition':
            row_factor = None

    factor_value = lambda row, factor: str(row.get(factor, 'All')) if factor else 'All'
    grouping = lambda row: (
        factor_value(row, row_factor),
        factor_value(row, facet_factor),
        factor_value(row, series_factor),
    )
    subject_col = options.get('subject_col') or 'participant_id'
    subject = lambda row, record: str(
        row.get(subject_col) or participant(record.get('subject', record.get('path')))
    )

    if mode == 'remeasure_table':
        return _remeasure_table(records, options, output, metadata_allowed)

    if mode == 'difference_table':
        rows = []
        for record, matches in records:
            allowed = [row for row in matches if metadata_allowed(row)]
            if not allowed:
                continue
            measure = record.get('measurements', {}).get('B_minus_A')
            if not measure:
                continue
            row = dict(allowed[0])
            row.update(
                filename=record['path'],
                participant_id=subject(row, record),
                Condition='B_minus_A',
            )
            for key, source, scale in [
                ('mean_amplitude_ERP', 'mean', 1),
                ('signed_auc_ERP', 'signed_auc', 1),
                ('peak_amplitude_ERP', 'peak_amplitude', 1),
                ('peak_latency_ms_ERP', 'peak_latency', 1000),
                ('fractional_area_latency_ms_ERP', 'fractional_area_latency', 1000),
            ]:
                row[key] = measure.get(source, '')
                if isinstance(row[key], (float, int)):
                    row[key] *= scale
            rows.append(row)
        if not rows:
            raise ValueError(
                'No saved B-minus-A waveform measurements found. Compute the ERP difference in Measure ERP first.'
            )
        path = output / 'ERP_difference_group_input.csv'
        with path.open('w', newline='', encoding='utf-8') as stream:
            writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
            writer.writeheader()
            writer.writerows(rows)
        return dict(
            csv=str(path),
            n_records=len(rows),
            method='Saved B_minus_A waveform measurements, not subtraction of peak/latency scalars',
        )

    order = options.get('level_order', {})

    def ordered(values, factor):
        values = set(values)
        preferred = order.get(factor, [])
        return [v for v in preferred if v in values] + sorted(values - set(preferred))

    raw_conditions = list(
        dict.fromkeys(
            str(row.get('Condition', ''))
            for _, matches in records
            for row in matches
            if metadata_allowed(row) and row.get('Condition')
        )
    )
    raw_conditions = [v for v in raw_conditions if v not in ['B_minus_A', 'B - A']]
    raw_conditions = ordered(raw_conditions, 'Condition')

    plot_diff = bool(options.get('plot_differences_only', False)) and mode in [
        'erp',
        'topo',
    ]
    include_conditions = bool(options.get('include_condition_erps', False))
    selected_conds = options.get('selected_conditions') or []
    condition_erps = [c for c in raw_conditions if not selected_conds or c in selected_conds]
    diff_pairs = []
    if plot_diff:
        for pair in options.get('difference_pairs', []):
            if isinstance(pair, (list, tuple)) and len(pair) == 2:
                cb, ca = str(pair[0]), str(pair[1])
                if cb != ca:
                    diff_pairs.append((cb, ca))
        if not diff_pairs and len(raw_conditions) >= 2:
            base = 'Freq' if 'Freq' in raw_conditions else raw_conditions[0]
            diff_pairs = [(c, base) for c in raw_conditions if c != base]
        conditions = [f'{cb} − {ca}' for cb, ca in diff_pairs]
        if include_conditions:
            conditions = condition_erps + conditions
    else:
        conditions = condition_erps

    if mode in ['rerp', 'ml']:
        conditions = [options.get('predictor', 'class') if mode == 'rerp' else 'AUC']

    raw_channels = [
        v.strip() for v in options.get('channels', 'Cz').split(',') if v.strip()
    ]
    channels = [v.lower() for v in raw_channels]
    selected_facets = set(options.get('selected_facets') or [])

    accumulated = {}
    grids = {}
    warnings = []
    tf_inputs = []
    tf_groups = {}
    tf_tmins = {}
    tf_counts = {}
    topo_records = []

    for record, matches in records:
        used = set()
        for row in matches:
            if not metadata_allowed(row):
                continue
            group = grouping(row)
            if selected_facets and facet_factor and group[1] not in selected_facets:
                continue
            person = subject(row, record)
            if mode in ['ersp', 'itc']:
                if (group, person) in used:
                    continue
                used.add((group, person))
                requested = set(channels)
                if not requested.issubset(
                    {str(v).lower() for v in record.get('labels', [])}
                ):
                    warnings.append(
                        f'Missing requested TF ROI channels: {record.get("subject")}'
                    )
                    continue
                code = json.dumps(group)
                tf_groups[code] = group
                epoch = record.get('profile', {}).get('epoch')
                if epoch:
                    tf_tmins.setdefault(code, set()).add(float(epoch[0]) * 1000)
                tf_inputs.append(
                    dict(
                        path=record['path'],
                        subject=person,
                        group=code,
                        condition_a_labels=next(
                            (
                                c.get('codes', [c['name']])
                                for c in record.get('profile', {}).get('conditions', [])
                                if c['name'] == options.get('condition_a', 'Freq')
                            ),
                            [options.get('condition_a', 'Freq')],
                        ),
                        condition_b_labels=next(
                            (
                                c.get('codes', [c['name']])
                                for c in record.get('profile', {}).get('conditions', [])
                                if c['name'] == options.get('condition_b', 'Rare')
                            ),
                            [options.get('condition_b', 'Rare')],
                        ),
                    )
                )
                accepted = record.get('accepted_events', [])
                if accepted:
                    duration = float(accepted[0].get('epoch_end_s', 0)) - float(
                        accepted[0].get('epoch_start_s', 0)
                    )
                    if duration > 0 and all(
                        abs(
                            float(event.get('epoch_start_s', 0)) / duration
                            - round(float(event.get('epoch_start_s', 0)) / duration)
                        )
                        < 1e-4
                        for event in accepted
                    ):
                        item = tf_inputs[-1]
                        for kind in ['a', 'b']:
                            name = options.get(
                                'condition_' + kind, 'Freq' if kind == 'a' else 'Rare'
                            )
                            accepted_labels = set(
                                item['condition_' + kind + '_labels']
                            ) | {name}
                            item['condition_' + kind + '_trials'] = sorted(
                                {
                                    round(float(event['epoch_start_s']) / duration)
                                    for event in accepted
                                    if event.get('label') in accepted_labels
                                }
                            )
                        if (
                            not item['condition_a_trials']
                            or not item['condition_b_trials']
                        ):
                            warnings.append(
                                f'Missing accepted A/B trials: {record.get("subject")}'
                            )
                            tf_inputs.pop()
                continue

            if plot_diff:
                times = np.asarray(record.get('times', []), dtype=float) * 1000
                labels = record.get('labels', [])
                ch_conds = record.get('channel_conditions', {})
                for cb, ca in diff_pairs:
                    cond_label = f'{cb} − {ca}'
                    if (group, person, cond_label) in used:
                        continue
                    raw_b = ch_conds.get(cb)
                    raw_a = ch_conds.get(ca)
                    if raw_b is None or raw_a is None:
                        continue
                    data_b = np.asarray(raw_b, dtype=float)
                    data_a = np.asarray(raw_a, dtype=float)
                    if data_b.shape != (len(labels), len(times)) or data_a.shape != (
                        len(labels),
                        len(times),
                    ):
                        continue
                    used.add((group, person, cond_label))
                    diff_data = data_b - data_a
                    if mode == 'topo':
                        mask = (times >= options.get('window_start', 300)) & (
                            times <= options.get('window_end', 600)
                        )
                        if not mask.any():
                            continue
                        vals = diff_data[:, mask].mean(axis=1)
                        ch_map = {
                            normalize_channel_name(ch): float(vals[i])
                            for i, ch in enumerate(labels)
                            if normalize_channel_name(ch) in ELECTRODE_COORDS_2D
                        }
                        if len(ch_map) >= 4:
                            topo_records.append((group, cond_label, person, ch_map))
                    else:
                        picks = [
                            i
                            for i, name in enumerate(labels)
                            if name.lower() in channels
                        ]
                        if len(picks) != len(channels):
                            warnings.append(
                                f'Missing requested ROI channels: {record.get("subject")}'
                            )
                            continue
                        wave = diff_data[picks].mean(axis=0)
                        key = group + (cond_label,)
                        grid = tuple(times.tolist())
                        if key in grids and grids[key] != grid:
                            warnings.append(
                                f'Incompatible time grid skipped: {record.get("subject")}'
                            )
                            continue
                        grids[key] = grid
                        accumulated.setdefault((key, person), []).append(wave)
                if not include_conditions:
                    continue

            condition = str(row.get('Condition', ''))
            if mode in ['erp', 'topo'] and condition not in conditions:
                continue
            if mode in ['rerp', 'ml']:
                condition = conditions[0]
            if (group, person, condition) in used:
                continue
            used.add((group, person, condition))
            times = np.asarray(record.get('times', []), dtype=float) * 1000
            labels = record.get('labels', [])
            if mode in ['erp', 'topo']:
                raw_cond = record.get('channel_conditions', {}).get(condition)
                if raw_cond is None:
                    warnings.append(
                        f'Missing channel waveforms: {record.get("subject")} / {condition}'
                    )
                    continue
                data = np.asarray(raw_cond, dtype=float)
                if data.shape != (len(labels), len(times)):
                    warnings.append(
                        f'Missing channel waveforms: {record.get("subject")} / {condition}'
                    )
                    continue
                if mode == 'topo':
                    mask = (times >= options.get('window_start', 300)) & (
                        times <= options.get('window_end', 600)
                    )
                    if not mask.any():
                        continue
                    vals = data[:, mask].mean(axis=1)
                    ch_map = {
                        normalize_channel_name(ch): float(vals[i])
                        for i, ch in enumerate(labels)
                        if normalize_channel_name(ch) in ELECTRODE_COORDS_2D
                    }
                    if len(ch_map) < 4:
                        warnings.append(
                            f'Insufficient scalp electrodes for topo: {record.get("subject")}'
                        )
                        continue
                    topo_records.append((group, condition, person, ch_map))
                    continue
                else:
                    picks = [
                        i for i, name in enumerate(labels) if name.lower() in channels
                    ]
                    if len(picks) != len(channels):
                        warnings.append(
                            f'Missing requested ROI channels: {record.get("subject")}'
                        )
                        continue
                    data = data[picks].mean(axis=0)
            else:
                model = record.get('regression' if mode == 'rerp' else 'decoding')
                if not model:
                    warnings.append(f'No saved {mode}: {record.get("subject")}')
                    continue
                times = np.asarray(model.get('times', []), dtype=float) * 1000
                if mode == 'ml':
                    data = np.asarray(model.get('auc', []), dtype=float)
                else:
                    predictors = model.get('predictors', [])
                    wanted = options.get('predictor', 'class')
                    if wanted not in predictors:
                        warnings.append(
                            f'Predictor {wanted} absent in {record.get("subject")} (available: {predictors})'
                        )
                        continue
                    picks = [
                        i
                        for i, name in enumerate(model.get('channels', []))
                        if name.lower() in channels
                    ]
                    if not picks:
                        continue
                    data = np.asarray(
                        model['coefficients'][predictors.index(wanted)], dtype=float
                    )[picks].mean(axis=0)
            key = group + (condition,)
            grid = tuple(times.tolist())
            if key in grids and grids[key] != grid:
                warnings.append(
                    f'Incompatible channel/time grid skipped: {record.get("subject")}'
                )
                continue
            grids[key] = grid
            accumulated.setdefault((key, person), []).append(data)

    if mode == 'topo' and topo_records:
        common_chs = sorted(
            set.intersection(*(set(ch_map.keys()) for _, _, _, ch_map in topo_records))
        )
        ok, _ = check_topoplot_suitability(common_chs)
        if not ok:
            raise ValueError(
                'Topography needs at least four common recognized scalp electrodes with spatial coverage.'
            )
        common_tuple = tuple(common_chs)
        for group, cond_label, person, ch_map in topo_records:
            key = group + (cond_label,)
            grids[key] = common_tuple
            vec = np.asarray([ch_map[ch] for ch in common_chs], dtype=float)
            accumulated.setdefault((key, person), []).append(vec)

    if mode in ['ersp', 'itc']:
        if not tf_inputs:
            raise ValueError(
                'No matching epoch recordings for grouped time-frequency computation.'
            )
        conditions = [
            options.get('condition_a', 'Freq'),
            options.get('condition_b', 'Rare'),
            'B − A',
        ]
        sources = {}
        for code, group in tf_groups.items():
            selected_inputs = [v for v in tf_inputs if v['group'] == code]
            if not selected_inputs:
                continue
            starts = tf_tmins.get(code, set())
            if len(starts) > 1:
                raise ValueError(
                    'Incompatible epoch starts in a displayed TF cell; harmonize epochs before averaging.'
                )
            job = dict(
                job_type='group_ersp_itc',
                epoch_tmin_ms=next(iter(starts)) if starts else None,
                inputs=selected_inputs,
                channel_name='ROI',
                roi_channels=raw_channels or ['Cz'],
                fmin_hz=options.get('fmin', 2),
                fmax_hz=options.get('fmax', 40),
                n_freqs=options.get('n_freqs', 24),
                baseline_start_ms=options.get('baseline_start', -200),
                baseline_end_ms=options.get('baseline_end', 0),
                n_perm=20,
            )
            with tempfile.TemporaryDirectory(dir=output, prefix='tf_work_') as temp:
                path = Path(temp) / 'job.json'
                path.write_text(json.dumps(job), encoding='utf-8')
                tf = run_engine(options['engine'], path)
            sources[code] = tf
            tf_counts[group] = tf['n_subjects']
            for condition, field in zip(
                conditions,
                [
                    f'{mode}_a_db' if mode == 'ersp' else 'itc_a',
                    f'{mode}_b_db' if mode == 'ersp' else 'itc_b',
                    'ersp_diff_db' if mode == 'ersp' else 'itc_diff',
                ],
            ):
                values = tf.get(field)
                if values is not None:
                    key = group + (condition,)
                    accumulated[(key, 'grand')] = [
                        np.asarray(values).reshape(
                            len(tf['freqs_hz']), len(tf['times_ms'])
                        )
                    ]
                    grids[key] = tuple(tf['times_ms'])
            warnings.extend(str(v) for v in tf.get('failed_files', []))
        (output / f'group_{mode}_source.json').write_text(
            json.dumps(sources), encoding='utf-8'
        )

    cells = {}
    for (key, person), data in accumulated.items():
        cells.setdefault(key, []).append(np.stack(data).mean(axis=0))
    if not cells:
        raise ValueError(
            f'No valid {mode} data in selected results. '
            + '; '.join(warnings[:6])
            + '. Models must be computed from epochs before their coefficients or decoding scores can be averaged.'
        )

    rows = ordered([key[0] for key in cells], row_factor)
    facets = ordered([key[1] for key in cells], facet_factor)
    if (series_factor and series_factor.casefold() in {"group", "cohort"} and
            options.get("include_unassigned") is False):
        assigned = {key: value for key, value in cells.items()
                    if str(key[2]).strip().casefold() not in {"unknown", "unassigned", ""}}
        if assigned:
            cells = assigned
    series = ordered([key[2] for key in cells], series_factor)
    conditions = [c for c in conditions if any(k[3] == c for k in cells)]

    font_size = float(options.get('font_size', 10))
    plt.rcParams.update(
        {
            'font.size': font_size,
            'font.family': plot_style.get('font_family', 'DejaVu Sans'),
            'svg.fonttype': 'none',
            'pdf.fonttype': 42,
        }
    )

    palette = options.get('colors', {})
    export_rows = []
    auto_size = bool(options.get('auto_size', False))

    if mode == 'topo':
        limit = options.get('color_limit')
        if not limit:
            limit = (
                max(
                    abs(np.stack(values).mean(axis=0)).max()
                    for values in cells.values()
                )
                or 1.0
            )
        if len(rows) == 1 and len(series) > 1:
            grid_rows = [('series', s) for s in series]
            grid_cols = [(rows[0], f, c) for f in facets for c in conditions]
        elif (
            len(rows) == 1
            and len(series) == 1
            and len(facets) > 1
            and len(conditions) > 1
        ):
            grid_rows = [('facet', f) for f in facets]
            grid_cols = [(rows[0], f, c) for f in [None] for c in conditions]
        else:
            grid_rows = [('row', r) for r in rows]
            grid_cols = [
                (r_item, f, c)
                for r_item in [None]
                for f in facets
                for c in conditions
            ]

        nrows = max(1, len(grid_rows))
        ncols = max(1, len(grid_cols))
        if auto_size:
            width = max(5.8, 2.2 * ncols + 1.5)
            height = max(3.4, 2.2 * nrows + 1.0)
        else:
            width = float(options.get('width') or max(8, 2.3 * ncols))
            height = float(options.get('height') or max(3.2, 2.3 * nrows))

        fig, axes = plt.subplots(
            nrows,
            ncols,
            squeeze=False,
            figsize=(width, height),
            layout='constrained',
        )

        # Precompute one RBF interpolation weight matrix across the common scalp grid
        first_labels = list(next(iter(grids.values())))
        ok, positions = check_topoplot_suitability(first_labels)
        if not ok:
            raise ValueError(
                'Topography needs at least four recognized scalp electrodes with spatial coverage.'
            )
        ch_order = list(positions.keys())
        xy = np.asarray([positions[ch] for ch in ch_order], dtype=float)
        radius = max(float(np.sqrt((xy**2).sum(axis=1)).max()), 0.5) * 1.05
        xx, yy = np.mgrid[-radius:radius:140j, -radius:radius:140j]
        head_mask = (xx**2 + yy**2) > (radius**2)
        grid_pts = np.column_stack([xx.ravel(), yy.ravel()])
        # Evaluate thin-plate spline basis weights once for all heads: W @ z
        rbf = RBFInterpolator(
            xy,
            np.eye(len(ch_order), dtype=float),
            kernel='thin_plate_spline',
            degree=1,
            smoothing=1e-4,
        )
        interp_weights = rbf(grid_pts)

        last_cf = None
        cmap_name = options.get('colormap', 'RdBu_r')
        for ri, (rk, rv) in enumerate(grid_rows):
            for ci, (r_fixed, f_fixed, cond) in enumerate(grid_cols):
                ax = axes[ri, ci]
                r_val = rv if rk == 'row' else r_fixed
                f_val = rv if rk == 'facet' else f_fixed
                s_val = rv if rk == 'series' else series[0]
                key = (r_val, f_val, s_val, cond)

                if ri == 0:
                    col_parts = [
                        label(facet_factor, f_val)
                        if f_val not in (None, 'All')
                        else '',
                        label('Condition', cond),
                    ]
                    col_title = ' · '.join(p for p in col_parts if p)
                    ax.set_title(
                        col_title, fontsize=font_size, fontweight='bold', pad=8
                    )

                if key not in cells:
                    ax.text(
                        0.5,
                        0.5,
                        'No data',
                        ha='center',
                        va='center',
                        transform=ax.transAxes,
                        fontsize=font_size - 1,
                        color='#64748B',
                    )
                    ax.set_xticks([])
                    ax.set_yticks([])
                    for sp in ax.spines.values():
                        sp.set_visible(False)
                else:
                    values = np.stack(cells[key])
                    mean = values.mean(axis=0)
                    labels = list(grids[key])
                    z = np.asarray([mean[labels.index(ch)] for ch in ch_order], dtype=float)
                    last_cf = _draw_unfold_topo(
                        ax=ax,
                        xy=xy,
                        z=z,
                        interp_weights=interp_weights,
                        xx=xx,
                        yy=yy,
                        head_mask=head_mask,
                        radius=radius,
                        cmap=cmap_name,
                        limit=limit,
                        smooth=options.get("smooth_scalp_maps", False),
                    )
                    if rk == 'series':
                        ax.text(
                            0.5,
                            -0.06,
                            f'n={len(values)}',
                            ha='center',
                            va='top',
                            transform=ax.transAxes,
                            fontsize=max(7.5, font_size - 2),
                            color='#475569',
                        )

                if ci == 0 and (
                    rk == 'series' or rk == 'facet' or (rk == 'row' and rv != 'All')
                ):
                    row_lbl = (
                        label(series_factor, rv)
                        if rk == 'series'
                        else (
                            label(facet_factor, rv)
                            if rk == 'facet'
                            else label(row_factor, rv)
                        )
                    )
                    ax.set_ylabel(
                        row_lbl,
                        fontsize=font_size,
                        fontweight='bold',
                        rotation=0,
                        ha='right',
                        va='center',
                        labelpad=12,
                    )

        if last_cf is not None:
            cbar = fig.colorbar(
                last_cf,
                ax=axes.ravel().tolist(),
                shrink=0.72,
                pad=0.02,
                ticks=[-limit, -limit / 2, 0.0, limit / 2, limit],
            )
            cbar.ax.set_yticklabels([f'{t:.2g}' for t in [-limit, -limit / 2, 0.0, limit / 2, limit]])
            cbar.set_label('Voltage [µV]')

        win_start = options.get('window_start', 300)
        win_end = options.get('window_end', 600)
        diff_tag = ' Difference' if plot_diff else ''
        fig.get_layout_engine().set(rect=(0.0, 0.0, 1.0, 0.93))
        fig.suptitle(
            f'Grand Average{diff_tag} Scalp Topographies ({int(win_start)}–{int(win_end)} ms)',
            fontsize=font_size + 1,
            fontweight='bold',
            y=0.98,
        )
    elif mode in ['ersp', 'itc']:
        ncols = len(facets) * len(conditions)
        nrows = len(rows)
        if auto_size:
            width = max(7.0, 3.2 * ncols)
            height = max(3.6, 2.8 * nrows)
        else:
            width = float(options.get('width') or max(8, 3 * ncols))
            height = float(options.get('height') or max(3, 3 * nrows))
        fig, axes = plt.subplots(
            nrows,
            ncols,
            squeeze=False,
            figsize=(width, height),
            layout='constrained',
        )
        for ri, row in enumerate(rows):
            for fi, facet in enumerate(facets):
                for ci, condition in enumerate(conditions):
                    ax = axes[ri, fi * len(conditions) + ci]
                    found = False
                    for si, serie in enumerate(series):
                        key = (row, facet, serie, condition)
                        if key not in cells:
                            continue
                        values = np.stack(cells[key])
                        mean = values.mean(axis=0)
                        name = f'{label(series_factor, serie)} (n={tf_counts.get(key[:3], len(values))})'
                        if len(series) > 1:
                            map_ax = ax.inset_axes(
                                [0, si / len(series), 1, 0.85 / len(series)]
                            )
                            map_ax.set_title(name, fontsize=8)
                        else:
                            map_ax = ax
                        times = grids[key]
                        low, high = (
                            (-3, 3)
                            if mode == 'ersp'
                            else ((-1, 1) if condition == 'B − A' else (0, 1))
                        )
                        if options.get('color_limit'):
                            low, high = (-options['color_limit'], options['color_limit'])
                        image = map_ax.imshow(
                            mean,
                            origin='lower',
                            aspect='auto',
                            extent=[
                                times[0],
                                times[-1],
                                tf['freqs_hz'][0],
                                tf['freqs_hz'][-1],
                            ],
                            cmap=options.get('colormap', 'RdBu_r'),
                            vmin=low,
                            vmax=high,
                        )
                        map_ax.set_xlabel('Time (ms)')
                        map_ax.set_ylabel('Hz')
                        if si == len(series) - 1:
                            fig.colorbar(
                                image,
                                ax=ax,
                                shrink=0.65,
                                label='dB' if mode == 'ersp' else 'ITC',
                            )
                        if len(series) > 1:
                            ax.axis('off')
                        found = True
                    title = ' · '.join(
                        v
                        for v in [
                            label(row_factor, row) if row != 'All' else '',
                            label(facet_factor, facet) if facet != 'All' else '',
                            label('Condition', condition),
                        ]
                        if v
                    )
                    ax.set_title(title, fontsize=font_size)
                    if not found:
                        ax.text(
                            0.5,
                            0.5,
                            'No data',
                            ha='center',
                            va='center',
                            transform=ax.transAxes,
                        )
    else:
        use_2d_facet_grid = (
            row_factor is None
            and len(rows) == 1
            and len(facets) > 1
            and len(conditions) > 1
        )
        if use_2d_facet_grid:
            nrows, ncols = len(facets), len(conditions)
        else:
            nrows, ncols = len(rows), len(facets) * len(conditions)

        if auto_size:
            width = max(6.8, 3.6 * ncols)
            height = max(3.8, 2.7 * nrows + 1.0)
        else:
            width = float(options.get('width') or max(8, 3 * ncols))
            height = float(options.get('height') or max(3, 3 * nrows))

        fig, axes = plt.subplots(
            nrows,
            ncols,
            squeeze=False,
            sharey=True,
            sharex=True,
            figsize=(width, height),
            layout='constrained',
        )

        legend_entries = {}
        show_window = bool(options.get('show_window', False)) and mode == 'erp'
        win_start = float(options.get('window_start', 300))
        win_end = float(options.get('window_end', 600))

        for ri in range(nrows):
            for ci_grid in range(ncols):
                ax = axes[ri, ci_grid]
                if use_2d_facet_grid:
                    row = rows[0]
                    facet = facets[ri]
                    condition = conditions[ci_grid]
                else:
                    row = rows[ri]
                    facet = facets[ci_grid // len(conditions)]
                    condition = conditions[ci_grid % len(conditions)]

                found = False
                if show_window and win_end > win_start:
                    ax.axvspan(
                        win_start,
                        win_end,
                        color=plot_style.get('window_color', '#F59E0B'),
                        alpha=0.18,
                        linewidth=0,
                        zorder=0,
                    )

                for si, serie in enumerate(series):
                    key = (row, facet, serie, condition)
                    if key not in cells:
                        continue
                    values = np.stack(cells[key])
                    mean = values.mean(axis=0)
                    sem = (
                        values.std(axis=0, ddof=1) / np.sqrt(len(values))
                        if len(values) > 1
                        else np.zeros_like(mean)
                    )
                    color = _resolve_color(palette, serie, si)
                    if not series_factor:
                        condition_colors = plot_style.get('condition_colors', ['#2563EB', '#DC2626', '#16A34A', '#9333EA'])
                        color = (plot_style.get('difference_color', '#475569')
                                 if condition not in raw_conditions else
                                 condition_colors[raw_conditions.index(condition) % len(condition_colors)])
                    times = np.asarray(grids[key])
                    rendered_mean = mean
                    smoothing = float(options.get("smoothing_ms", 0))
                    if smoothing > 0 and len(times) > 1:
                        span = float(np.median(np.diff(times)))
                        if span > 0:
                            from scipy.ndimage import uniform_filter1d
                            width = min(len(mean), max(1, round(smoothing / span)))
                            rendered_mean = uniform_filter1d(mean, size=width, mode="nearest")
                    disp_name = label(series_factor, serie)
                    legend_entries.setdefault(
                        serie,
                        (color, disp_name, len(values)),
                    )
                    prev_c, prev_n_lbl, prev_n = legend_entries[serie]
                    if len(values) > prev_n:
                        legend_entries[serie] = (prev_c, prev_n_lbl, len(values))

                    ax.plot(
                        times,
                        rendered_mean,
                        color=color,
                        lw=float(options.get('line_width', 1.5)),
                    )
                    band = options.get('error', 'SEM')
                    if band != 'None' and smoothing <= 0:
                        spread = sem * (
                            stats.t.ppf(0.975, len(values) - 1)
                            if band == '95% CI' and len(values) > 1
                            else 1
                        )
                        ax.fill_between(
                            times,
                            mean - spread,
                            mean + spread,
                            color=color,
                            alpha=0.15,
                            linewidth=0,
                        )
                    for index, time in enumerate(times):
                        export_rows.append(
                            [
                                row,
                                facet,
                                serie,
                                condition,
                                time,
                                mean[index],
                                sem[index],
                                len(values),
                            ]
                        )
                    found = True

                ax.axhline(
                    0.5 if mode == 'ml' else 0, color='#64748B', lw=0.7, ls='--'
                )
                ax.axvline(0, color='#64748B', lw=0.7, ls='--')
                if options.get('x_min') is not None or options.get('x_max') is not None:
                    ax.set_xlim(options.get('x_min'), options.get('x_max'))
                if options.get('y_min') is not None or options.get('y_max') is not None:
                    ax.set_ylim(options.get('y_min'), options.get('y_max'))
                if ri == nrows - 1:
                    ax.set_xlabel(plot_style.get('time_label', 'Time (ms)'))
                if ci_grid == 0:
                    ax.set_ylabel('AUC' if mode == 'ml' else plot_style.get('amplitude_label', 'Amplitude (µV)'))

                title = ' · '.join(
                    v
                    for v in [
                        label(row_factor, row) if row != 'All' else '',
                        label(facet_factor, facet) if facet != 'All' else '',
                        label('Condition', condition),
                    ]
                    if v
                )
                ax.set_title(title, fontsize=font_size, fontweight='bold')
                if not found:
                    ax.text(
                        0.5,
                        0.5,
                        'No data',
                        ha='center',
                        va='center',
                        transform=ax.transAxes,
                    )
                ax.spines[['right', 'top']].set_visible(False)

        if options.get('negative_up', False) and mode != 'ml':
            axes[0, 0].yaxis.set_inverted(True)

        roi_text = ', '.join(raw_channels) if raw_channels else 'Cz'
        title_prefix = (
            ('Grand Average ERPs and Differences' if include_conditions else 'Grand Average ERP Differences')
            if (mode == 'erp' and plot_diff)
            else (
                'Grand Average ERPs'
                if mode == 'erp'
                else ('rERP Coefficients' if mode == 'rerp' else 'ML Decoding AUC')
            )
        )
        header_title = (
            title_prefix if mode == 'ml' else f'{title_prefix}  ·  ROI: {roi_text}'
        )
        if legend_entries:
            handles = [
                Line2D(
                    [0],
                    [0],
                    color=col,
                    lw=max(2.0, float(options.get('line_width', 1.5))),
                    label=f'{disp} (n={n_p})' if series_factor else f'n={n_p}',
                )
                for col, disp, n_p in legend_entries.values()
            ]
            fig.get_layout_engine().set(rect=(0.0, 0.0, 1.0, 0.89))
            fig.suptitle(
                header_title, fontsize=font_size + 1, fontweight='bold', y=0.99
            )
            fig.legend(
                handles=handles,
                loc='upper center',
                ncol=min(len(handles), 6),
                frameon=False,
                fontsize=font_size,
                bbox_to_anchor=(0.5, 0.945),
            )
        else:
            fig.get_layout_engine().set(rect=(0.0, 0.0, 1.0, 0.93))
            fig.suptitle(
                header_title, fontsize=font_size + 1, fontweight='bold', y=0.98
            )

    stem = output / f'GrandAverage_{mode}'
    paths = []
    preview = bool(options.get('preview_only'))
    for suffix in (['png'] if preview else ['png', 'svg', 'pdf']):
        path = stem.with_suffix('.' + suffix)
        fig.savefig(
            path,
            dpi=120 if preview else int(options.get('dpi', 300)),
            facecolor='white',
            bbox_inches='tight',
        )
        paths.append(str(path))
    plt.close(fig)
    if preview:
        return dict(paths=paths, warnings=list(dict.fromkeys(warnings)),
                    n_matched_files=len(records))
    if export_rows:
        with stem.with_suffix('.csv').open('w', newline='', encoding='utf-8') as stream:
            writer = csv.writer(stream)
            writer.writerow(
                [
                    'row',
                    'facet',
                    'series',
                    'condition',
                    'time_ms',
                    'mean',
                    'sem',
                    'n_participants',
                ]
            )
            writer.writerows(export_rows)
    manifest = dict(
        options=options,
        n_matched_files=len(records),
        warnings=list(dict.fromkeys(warnings)),
        method='Equal participant weighting; within-participant/cell records averaged first. 95% CI is a pointwise t interval across participants; n=1 has no between-participant error estimate. No significance inferred from visual separation. TF maps are recomputed from epochs; ITC is mean participant ITC, not pooled trial phase locking.',
    )
    stem.with_suffix('.json').write_text(
        json.dumps(manifest, indent=2), encoding='utf-8'
    )
    return dict(
        paths=paths, warnings=manifest['warnings'], n_matched_files=len(records)
    )


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, stop_engine)
    try:
        options = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8'))
        result = render(options)
        Path(sys.argv[2]).write_text(
            json.dumps(result, allow_nan=False), encoding='utf-8'
        )
    except Exception as error:
        traceback.print_exc()
        sys.exit(1)
