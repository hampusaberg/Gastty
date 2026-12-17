#!/usr/bin/python3
"""Minimal packet recorder for SSHPowerTests. No real SSH connection."""
import os
import struct
import sys
import time
from pathlib import Path

directory = Path(os.environ["SFTP_TEST_DIR"])
source = sys.stdin.buffer
sink = sys.stdout.buffer


def number(value):
    return struct.pack(">I", value)


with (directory / "requests").open("w") as log:
    while header := source.read(4):
        packet = source.read(int.from_bytes(header, "big"))
        kind, seq = packet[0], packet[1:5]
        print(kind, file=log, flush=True)
        if kind == 1:  # INIT
            response = bytes([2]) + number(3)
        elif kind == 7:  # LSTAT
            response = bytes([105]) + seq + number(0)
        elif kind == 3:  # OPEN
            if os.environ.get("PAUSE_OPEN"):
                deadline = time.monotonic() + 5
                while not (directory / "cancelled").exists():
                    assert time.monotonic() < deadline
                    time.sleep(0.005)
            response = bytes([102]) + seq + number(1) + b"h"
        else:
            if kind == 200:
                assert b"posix-rename@openssh.com" in packet
            response = bytes([101]) + seq + number(8 if kind == 200 else 0)
        sink.write(number(len(response)) + response)
        sink.flush()
