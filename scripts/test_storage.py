import json
import unittest
from storage_inventory import capacity, redact


class StorageTests(unittest.TestCase):
    def test_mismatched_capacity(self):
        self.assertEqual(capacity([4000, 1000, 1000, 500, 500, 250]), 3250)

    def test_largest_disk_residue(self):
        self.assertEqual(capacity([4000, 1000, 500, 250]), 1750)

    def test_single_or_empty_pool_has_no_redundancy(self):
        self.assertEqual(capacity([4000]), 0)
        self.assertEqual(capacity([100, 100]), 100)

    def test_invalid_sizes(self):
        for sizes in ([], [0, 100], [-1, 100]):
            with self.assertRaises(ValueError):
                capacity(sizes)

    def test_serial_redaction_is_recursive(self):
        report = {"block": [{"serial": "private", "nested": {"SERIAL": "also-private"}}]}
        self.assertNotIn("private", json.dumps(redact(report)))
        self.assertIn("private", json.dumps(redact(report, True)))


if __name__ == "__main__":
    unittest.main()
