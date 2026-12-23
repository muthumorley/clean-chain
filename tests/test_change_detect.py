import unittest

try:
    import numpy as np
except ImportError:  # keep Step 1 tests runnable without numpy
    np = None

from cleanchain.satellite import bbox

if np is not None:
    from cleanchain.change_detect import change_index


def make_before(h=50, w=50, seed=0):
    """A vegetated site: high near-infrared, low red. Light 1% sensor noise."""
    rng = np.random.default_rng(seed)
    base = np.stack([np.full((h, w), 500.0), np.full((h, w), 3000.0), np.full((h, w), 1500.0)])
    return base * rng.normal(1.0, 0.01, base.shape)


@unittest.skipIf(np is None, "numpy not installed")
class ChangeTests(unittest.TestCase):
    def test_no_change_gives_near_zero(self):
        r = change_index(make_before(seed=1), make_before(seed=2))
        self.assertLess(r.change_index, 0.05)

    def test_new_pile_is_detected(self):
        before, after = make_before(seed=1), make_before(seed=2)
        # 15x15 patch (9% of the box) turns to bare, built-up-like surface
        after[:, 10:25, 10:25] = np.array([1500.0, 1800.0, 2500.0])[:, None, None]
        r = change_index(before, after)
        self.assertTrue(0.3 < r.change_index < 0.6, r)
        self.assertAlmostEqual(r.flagged_fraction, 0.09, delta=0.01)

    def test_bigger_change_scores_higher(self):
        before = make_before(seed=1)
        small, big = make_before(seed=2), make_before(seed=3)
        small[:, 0:10, 0:10] = np.array([1500.0, 1800.0, 2500.0])[:, None, None]
        big[:, 0:25, 0:25] = np.array([1500.0, 1800.0, 2500.0])[:, None, None]
        self.assertLess(change_index(before, small).change_index, change_index(before, big).change_index)

    def test_site_wide_seasonal_shift_is_ignored(self):
        before = make_before(seed=1)
        after = make_before(seed=2)
        after[1] *= 0.8          # whole scene gets less near-infrared (autumn): not a local change
        self.assertLess(change_index(before, after).change_index, 0.05)

    def test_too_much_cloud_returns_none_not_a_guess(self):
        before, after = make_before(seed=1), make_before(seed=2)
        after[:, :, :30] = np.nan   # 60% of the box is cloud-masked
        r = change_index(before, after)
        self.assertIsNone(r.change_index)
        self.assertIn("clear pixels", r.reason)

    def test_some_cloud_is_tolerated(self):
        before, after = make_before(seed=1), make_before(seed=2)
        after[:, :, :10] = np.nan   # 20% masked
        self.assertIsNotNone(change_index(before, after).change_index)

    def test_index_never_exceeds_one(self):
        before, after = make_before(seed=1), make_before(seed=2)
        after[:, :, :] = np.array([1500.0, 1800.0, 2500.0])[:, None, None]
        after[:, 0:5, :] = before[:, 0:5, :]    # tiny stable strip so the median shift cannot hide it
        self.assertLessEqual(change_index(before, after).change_index, 1.0)

    def test_shape_mismatch_raises(self):
        with self.assertRaises(ValueError):
            change_index(make_before(50, 50), make_before(40, 40))


class BboxTests(unittest.TestCase):
    def test_one_km_box_is_about_one_km(self):
        b = bbox(52.4, 16.9, 1.0)
        km_ns = (b["north"] - b["south"]) * 110.574
        self.assertAlmostEqual(km_ns, 1.0, delta=0.01)
        self.assertTrue(b["west"] < 16.9 < b["east"] and b["south"] < 52.4 < b["north"])


if __name__ == "__main__":
    unittest.main()
