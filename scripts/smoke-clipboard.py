"""PTY side of AppKitSmoke's two Cmd+V events, using the private test pasteboard."""
import base64
import os
import re
import signal
import termios
import tty


def response():
    data = b""
    while b"status=DONE" not in data or not data.endswith(b"\x1b\\"):
        data += os.read(0, 4096)
    return data


def read(mime, password=b""):
    os.write(1, b"\x1b]5522;type=read:name=c21va2U=" + password + b";" + base64.b64encode(mime) + b"\x1b\\")
    return response()


saved = termios.tcgetattr(0)
try:
    signal.alarm(12)
    tty.setraw(0)
    os.write(1, b"\x1b[?5522hREADY-TEXT\r\n")
    event = response()
    listing = base64.b64encode(b"text/plain\n")
    assert b"mime=Lg==" in event and b";" + listing + b"\x1b\\" in event
    password = re.search(rb":pw=[^\x1b:;]+", event).group()
    text = base64.b64encode(b"smoke text")
    assert listing in read(b".")
    assert text in read(b"text/plain", password)
    combined = read(b". text/plain")
    assert listing in combined and text in combined
    os.write(1, b"READY-EMPTY\r\n")
    event = response()
    assert b"mime=Lg==" in event and listing not in event
    assert b"mime=Lg==\x1b\\" in read(b".")
    os.write(1, b"PASTE-PASSED\r\n")
finally:
    os.write(1, b"\x1b[?5522l")
    termios.tcsetattr(0, termios.TCSANOW, saved)
