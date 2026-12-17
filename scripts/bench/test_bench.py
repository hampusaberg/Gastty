"""Non-GUI checks. Run with /usr/bin/python3 -B scripts/bench/test_bench.py."""
import os
from pathlib import Path
import pty
import select
import subprocess as sp
import tempfile
import unittest
from unittest.mock import Mock, patch

import bench


class BenchmarkTests(unittest.TestCase):
    def test_stats_exclude_missing_signals(self):
        rows = [{"values": {"window_ms": n}} for n in range(1, 11)]
        rows[0]["values"]["prompt_ms"] = 20
        summary = bench.summarize(rows)
        self.assertEqual(summary["window_ms"]["median"], 5.5)
        self.assertEqual(summary["window_ms"]["p90"], 9)
        self.assertAlmostEqual(summary["window_ms"]["stddev"], (82.5 / 9) ** .5)
        self.assertEqual(summary["prompt_ms"], {"n": 1, "median": 20, "p90": 20, "stddev": 0})

    def test_barrier_waits_and_restores_tty(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            (home / "primary").touch()
            (home / "mixed").write_bytes(b"payload")
            for reply, status in ((b"0n", "0 0"), (b"3n", "0 1"), (b"", "0 1")):
                with self.subTest(reply=reply):
                    done = home / "cat.done"
                    pid, fd = pty.fork()
                    if not pid:
                        os.execv("/bin/zsh", ["zsh", "-fc", """
                            ZDOTDIR=$1
                            source "$2"
                            # As in ZLE, start in noncanonical mode.
                            stty -icanon
                            saved_tty=$(stty -g)
                            bench_command 0 <<< cat
                            [[ $(stty -g) == "$saved_tty" ]]
                        """, "test", tmp, str(bench.HERE / "zshrc")])
                    try:
                        output = b""
                        while not output.endswith(b"\x1b[5n"):
                            self.assertTrue(select.select([fd], [], [], 3)[0], output)
                            chunk = os.read(fd, 100)
                            self.assertTrue(chunk, output)
                            output += chunk
                        self.assertIn(b"payload", output)
                        os.write(fd, b"\x1b[")
                        self.assertFalse(select.select([fd], [], [], .05)[0])
                        self.assertFalse(done.exists())
                        # Empty reply leaves the second read to time out.
                        if reply:
                            os.write(fd, reply)
                        self.assertTrue(select.select([fd], [], [], 8)[0], "tty did not close")
                        _, exit_status = os.waitpid(pid, 0)
                        pid = None
                        self.assertEqual(exit_status, 0)
                        self.assertEqual(done.read_text().strip(), status)
                        done.unlink()
                    finally:
                        os.close(fd)
                        if pid:
                            os.waitpid(pid, 0)

    def test_markers(self):
        with tempfile.TemporaryDirectory() as tmp:
            s = bench.Session(Path(tmp), {"id": "test", "executable": ""}, None)
            s.process = Mock()
            s.process.poll.return_value = None
            s.send = Mock()
            (s.home / "ready.123.tmp").touch()
            self.assertFalse(s.markers())
            done = s.home / "cat.done"
            for data in (b"", b"0", b"0 ", b"0 0", b"0 bad\n",
                         b"0 0 0\n", b"1 0\n", b"0 1\n", b"0 \xff\n"):
                with self.subTest(data=data):
                    done.write_bytes(data)
                    with self.assertRaises(RuntimeError):
                        s.timed("cat")
            done.write_bytes(b"0 0\n")
            with patch.object(bench, "clock", side_effect=[10, 10, 10, 12]):
                self.assertEqual(s.timed("cat"), 2)

    @patch.object(bench, "command", return_value="11 10\n12 11\n13 12\n14 11\n22 21")
    @patch.object(bench.os, "kill")
    def test_cleanup_through_inaccessible_login(self, kill, command):
        s = Mock(pid=10)
        s.process.poll.return_value = None
        # 11 = inaccessible login, 12 = shell, 13 = producer, 14 predates
        # launch, 22 belongs to a different tree. Simulate PID reuse for 13.
        births = {10: 100, 11: 0, 12: 102, 13: 103, 14: 80, 22: 120}
        probe = Mock()
        probe.birth.side_effect = lambda pid, parent: 300 if pid == 13 and not parent else births[pid]

        def denied(pid, sig):
            births[pid] = 0
            raise PermissionError

        kill.side_effect = denied
        with patch.object(bench, "clock", side_effect=[0, 2, 3, 3.1]):
            bench.cleanup([s], probe)
        s.close.assert_called_once()
        probe.birth.assert_any_call(12, 11)
        probe.birth.assert_any_call(13, 12)
        kill.assert_called_once_with(12, bench.signal.SIGTERM)

    def test_owned_tree_only(self):
        with tempfile.TemporaryDirectory(dir="/private/tmp") as tmp:
            work = Path(tmp)
            probe = bench.build_probe(work)
            s = bench.Session(work, {"id": "test", "executable": "/bin/sleep"}, probe)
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
