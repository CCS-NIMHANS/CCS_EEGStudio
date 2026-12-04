import csv
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import numpy as np

ASSETS = Path(__file__).parents[1] / 'assets'
sys.path.insert(0, str(ASSETS))
spec = importlib.util.spec_from_file_location('erp_combined_figures', ASSETS / 'erp_group_figures.py')
figures = importlib.util.module_from_spec(spec)
spec.loader.exec_module(figures)


class CombinedFigureTests(unittest.TestCase):
    def test_combined_plot_retains_conditions_and_computes_paired_waveform_difference(self):
        times = np.linspace(-.2, .8, 21)
        records = []
        for subject in ['S01', 'S02']:
            record = dict(subject=subject, path=f'{subject}.edf', times=times.tolist(), labels=['Cz'],
                          channel_conditions={'Freq': [np.ones(21).tolist()], 'Rare': [(np.ones(21) * 4).tolist()]})
            rows = [dict(participant_id=subject, Condition=c) for c in ['Freq', 'Rare']]
            records.append((record, rows))
        with tempfile.TemporaryDirectory() as directory:
            options = dict(folder=directory, output_dir=directory, mode='erp', channels='Cz',
                           plot_differences_only=True, include_condition_erps=True,
                           selected_conditions=['Freq', 'Rare'], difference_pairs=[['Rare', 'Freq']], dpi=60, smoothing_ms=80)
            with patch.object(figures, '_load_compact_records', return_value=records):
                result = figures.render(options)
            self.assertFalse(result['warnings'])
            with tempfile.TemporaryDirectory() as preview_dir:
                with patch.object(figures, '_load_compact_records', return_value=records):
                    preview = figures.render(dict(options, output_dir=preview_dir,
                                                  preview_only=True))
                self.assertEqual(len(preview['paths']), 1)
                self.assertEqual([p.suffix for p in Path(preview_dir).iterdir()], ['.png'])

            with (Path(directory) / 'GrandAverage_erp.csv').open() as stream:
                rows = list(csv.DictReader(stream))
            means = {condition: [float(r['mean']) for r in rows if r['condition'] == condition]
                     for condition in ['Freq', 'Rare', 'Rare − Freq']}
            for condition, expected in [('Freq', 1), ('Rare', 4), ('Rare − Freq', 3)]:
                self.assertEqual(len(means[condition]), 21)
                np.testing.assert_allclose(means[condition], expected)
            self.assertTrue(all(int(r['n_participants']) == 2 for r in rows))


if __name__ == '__main__':
    unittest.main()
