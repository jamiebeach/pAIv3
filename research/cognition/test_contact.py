import unittest
from dataclasses import asdict
from math import exp

from docs.research.experience_probe import response
from research.cognition.contact import Contact, Sample, experiment


class ContactTests(unittest.TestCase):
    def test_matches_reference_at_both_rates(self):
        for case, mode in (("hold", "steady"), ("loss", "gap"), ("withdraw", "off")):
            for hz in (1, 10):
                samples = experiment(hz, case)["samples"]
                for item in samples[:-1]:
                    expected = response(30, item["at_ms"]/1000, mode)
                    self.assertEqual(item["state"], expected[0])
                    for name, v in zip(("onset", "residue"), expected[1:]):
                        if v is None:
                            self.assertIsNone(item[name])
                        else:
                            self.assertAlmostEqual(item[name], v, places=12)
        hold = experiment(10, "hold")["samples"]
        self.assertLess(hold[1]["onset"], hold[0]["onset"])
        self.assertGreater(hold[1]["residue"], hold[0]["residue"])
        self.assertGreater(hold[3]["residue"], hold[4]["residue"])

    def test_identical_count_distinct_duration(self):
        clicks = experiment(1, "clicks")
        brushes = experiment(10, "brushes")
        self.assertEqual(clicks["contact_count"], brushes["contact_count"])
        self.assertEqual(clicks["single_impulse_at_45s"], brushes["single_impulse_at_45s"])
        self.assertTrue(all(s["state"] != "held" for s in clicks["samples"]))
        self.assertEqual(clicks["samples"][3]["residue"], 0)
        self.assertGreater(brushes["samples"][3]["residue"], 0)
        self.assertLess(brushes["samples"][3]["residue"], experiment(1, "hold")["samples"][3]["residue"])

    def test_no_double_application_or_resurrection(self):
        c = Contact(3, True)
        self.assertTrue(c.apply(3, 5, "hold", 3000, region="arm", start=0))
        before = asdict(c)
        self.assertFalse(c.apply(3, 5, "hold", 3000, region="arm", start=0))
        self.assertFalse(c.apply(2, 6, "release", 4000))
        self.assertFalse(c.apply(3, 7, "hold", 4000, region="arm", start=2000))
        self.assertEqual(asdict(c), before)
        c.withdraw()
        self.assertEqual(c.sample(3000), Sample("off", None, None, None))
        self.assertFalse(c.apply(3, 8, "click", 3001, region="arm"))
        self.assertIsNone(c.region)
        self.assertEqual(c.intensity, 0)
        self.assertFalse(Contact(4).apply(4, 1, "click", 1, region="arm"))

    def test_expiry_region_change_and_missing_confirmation(self):
        c = Contact(3, True)
        c.apply(3, 1, "hold", 3000, region="arm", start=0)
        first = c.sample(3000)
        self.assertEqual(c.sample(3001).state, "unknown")
        self.assertLess(c.sample(3500).residue, first.residue)
        c.apply(3, 2, "hold", 4000, region="shoulder", start=3000)
        self.assertAlmostEqual(c.sample(4000).onset, exp(-.25))
        self.assertAlmostEqual(c.sample(4000).residue, 1 - exp(-.05))
        old = asdict(c)
        self.assertEqual(c.sample(184000), Sample("expired", None, None, None))
        self.assertEqual(c.sample(86400000).state, "expired")
        self.assertEqual(asdict(c), old)
        c.apply(3, 3, "hold", 86401000, region="shoulder", start=86400000)
        self.assertAlmostEqual(c.sample(86401000).residue, 1 - exp(-.05))

    def test_new_confirmation_after_loss(self):
        c = Contact(2, True)
        c.apply(2, 0, "hold", 1000, start=0, region="arm")
        c.apply(2, 1, "gap", 1000)
        self.assertIsNone(c.sample(1000).onset)
        c.apply(2, 2, "hold", 62000, start=61000, region="arm")
        self.assertAlmostEqual(c.sample(62000).onset, exp(-.25))
        self.assertAlmostEqual(c.intensity, 1 - (1 - (1 - exp(-.05)) * exp(-1)) * exp(-.05))
        self.assertEqual(set(asdict(c.sample(62000))), {"state", "region", "onset", "residue"})
