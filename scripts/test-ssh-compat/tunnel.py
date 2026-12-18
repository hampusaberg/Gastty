"""Kill a disposable owner of the app's SSHService against the Docker sshd."""
import os
import socket
import subprocess
import sys
import time

with socket.socket() as reservation:
    reservation.bind(("127.0.0.1", 0))
    address = reservation.getsockname()

with subprocess.Popen([sys.argv[1], "debian", "tunnel", str(address[1])]) as owner:
    try:
        deadline = time.monotonic() + 8
        while True:
            try:
                with socket.create_connection(address, timeout=1) as stream:
                    assert stream.recv(256).startswith(b"SSH-")
                break
            except ConnectionRefusedError:
                assert owner.poll() is None and time.monotonic() < deadline
                time.sleep(0.02)
        ssh = int(subprocess.check_output(["pgrep", "-P", str(owner.pid), "-x", "ssh"]))
        assert os.getpgid(ssh) == ssh
    finally:
        start = time.monotonic()
        owner.kill()
        owner.wait()

while True:
    try:
        os.killpg(ssh, 0)
    except ProcessLookupError:
        break
    except PermissionError:
        pass
    assert time.monotonic() - start < 1, "SSH group survived owner SIGKILL"
    time.sleep(0.01)
with socket.socket() as check:
    assert check.connect_ex(address) != 0
print(f"PASS owner SIGKILL closed listener and SSH group {ssh} in {time.monotonic()-start:.3f}s")
