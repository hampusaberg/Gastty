"""Non-GUI checks. Run with /usr/bin/python3 -B scripts/bench/test_bench.py."""
from pathlib import Path
import subprocess as sp
import tempfile
import unittest

import bench


class BenchmarkTests(unittest.TestCase):
    def test_stats_exclude_missing_signals(self):
        rows = [{"values": {"window_ms": n}} for n in range(1, 11)]
        rows[0]["values"]["prompt_ms"] = 20
        summary = bench.summarize(rows)
        self.assertEqual(summary["window_ms"]["median"], 5.5)
        self.assertEqual(summary["window_ms"]["p90"], 9)
        self.assertAlmostEqual(summary["window_ms"]["stddev"], 8.25 ** .5)
        self.assertEqual(summary["prompt_ms"], {"n": 1, "median": 20, "p90": 20, "stddev": 0})

    def test_owned_tree_only(self):
        with tempfile.TemporaryDirectory(dir="/private/tmp") as tmp:
            work = Path(tmp)
            probe = bench.build_probe(work)
            s = bench.Session(work, {"id": "test"}, probe)
            other = sp.Popen(["/bin/sleep", "20"])
            try:
                # The helper survives its parent unless cleanup finds it.
                s.process = sp.Popen(["/bin/sh", "-c", "/bin/sleep 20 & echo $!; wait"],
                                     stdout=sp.PIPE, start_new_session=True)
                s.pid = s.process.pid
                with s.process.stdout as out:
                    child = int(out.readline())
                self.assertTrue(probe.birth(child, s.pid))
                bench.cleanup([s], probe)
                self.assertIsNotNone(s.process.poll())
                self.assertFalse(probe.birth(child, 0))
                self.assertIsNone(other.poll())
            finally:
                s.close()
                other.terminate()
                other.wait()


if __name__ == "__main__":
    unittest.main()
