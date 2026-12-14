from math import exp
import unittest

from research.cognition.cadence import histories, interval95, keys, packets
from research.cognition.temporal import TAUS_MS, Traces, Vote, Window


class TemporalTests(unittest.TestCase):
    def test_constant_and_subdivided_exposure(self):
        full, split = Traces(), Traces()
        full.update(0, 3000, 1)
        for a, b in [(0, 12), (12, 532), (532, 2901), (2901, 3000)]:
            split.update(a, b, 1)
        for tau, x, y in zip(TAUS_MS, full.at(3000), split.at(3000)):
            self.assertAlmostEqual(x, 1 - exp(-3000 / tau), places=13)
            self.assertAlmostEqual(x, y, places=13)

    def test_no_input_supplied_by_a_gap(self):
        bank = Traces()
        bank.update(0, 1000, 1)
        anchor = bank.at(1000)
        for tau, x, earlier in zip(TAUS_MS, bank.at(11000), anchor):
            self.assertAlmostEqual(x, earlier * exp(-10000 / tau), places=13)
        self.assertEqual(bank.anchor, 1000)
        bank.update(11000, 12000, -1)
        for tau, x, earlier in zip(TAUS_MS, bank.at(12000), anchor):
            self.assertAlmostEqual(x, earlier * exp(-11000 / tau) - (1 - exp(-1000 / tau)))
        with self.assertRaises(ValueError):
            bank.at(11999)

    def test_duplicates_and_overlap(self):
        items = [(0, 1000, -1), (1000, 3000, 1)]
        self.assertEqual(keys(items), keys([items[0]] * 7 + items + [items[0], items[1]]))
        for cls in (Traces, Window, Vote):
            channel = cls()
            channel.update(0, 1000, -1)
            with self.assertRaises(ValueError):
                channel.update(500, 1500, 1)

    def test_five_second_cut_and_coalescing(self):
        win = Window()
        win.update(0, 4000, 1)
        win.update(4000, 5000, 1)
        self.assertEqual(len(win.intervals), 1)
        win.update(5000, 7000, -1)
        self.assertEqual(win.integral(), 1000)
        win.update(15000, 15500, -1)
        self.assertEqual(win.integral(), -500)

    def test_packet_split_keeps_elapsed_time_and_mirror_balance(self):
        base = list(histories(0))
        self.assertEqual(sum(y for _, y, _ in base), 32)
        for sides, _, seed in base:
            regular = keys(packets(sides, "regular", seed))
            for f in ("split", "jitter"):
                self.assertEqual(regular[-2:], keys(packets(sides, f, seed))[-2:])
        self.assertEqual(interval95([.125] * 32), [.125, .125])
