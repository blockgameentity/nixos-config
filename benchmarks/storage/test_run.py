import os
from pathlib import Path
import tempfile
import unittest

from run import COMBINATIONS, cargo_command, validate_root


class BenchmarkTests(unittest.TestCase):
    def test_full_matrix(self):
        self.assertEqual(set(COMBINATIONS), {
            ("local", "local", "local"),
            ("nfs", "remote", "local"), ("nfs", "local", "remote"), ("nfs", "remote", "remote"),
            ("webdav", "local", "remote"), ("webdav", "remote", "local"), ("webdav", "remote", "remote"),
        })
        self.assertIn(("local", "local", "local"), COMBINATIONS)
        self.assertIn(("webdav", "remote", "remote"), COMBINATIONS)
        self.assertIn(("nfs", "remote", "local"), COMBINATIONS)
        self.assertIn(("nfs", "local", "remote"), COMBINATIONS)

    def test_baseline_disables_cache_and_incremental(self):
        _, env = cargo_command(Path("Cargo.toml"), Path("target"))
        self.assertEqual(env["RUSTC_WRAPPER"], "")
        self.assertEqual(env["CARGO_INCREMENTAL"], "0")

    def test_independent_variants(self):
        _, cache = cargo_command(Path("Cargo.toml"), Path("target"), True, False)
        self.assertEqual(cache["CARGO_INCREMENTAL"], "0")
        self.assertEqual(cache["RUSTC_WRAPPER"], "sccache")
        _, incremental = cargo_command(Path("Cargo.toml"), Path("target"), False, True)
        self.assertEqual(incremental["CARGO_INCREMENTAL"], "1")
        self.assertEqual(incremental["RUSTC_WRAPPER"], "")

    def test_rejects_nonempty_and_broad_roots(self):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "production").write_text("keep")
            with self.assertRaises(ValueError):
                validate_root(Path(directory))
            with self.assertRaises(ValueError):
                validate_root(Path("/"))


if __name__ == "__main__":
    unittest.main()
