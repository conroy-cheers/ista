#!/usr/bin/env python3
"""Fake K+DCAN cable: a pty that echoes and answers BMW-FAST telegrams."""

import argparse
import json
import os
import signal
import time
import tty


def checksum(data):
    return sum(data) & 0xFF


def telegram(target, source, payload):
    if len(payload) < 0x40:
        head = bytes([0x80 | len(payload), target, source])
    else:
        head = bytes([0x80, target, source, len(payload)])
    body = head + payload
    return body + bytes([checksum(body)])


def take_telegram(buffer):
    """Return (target, source, payload) and drop it from buffer, else None."""
    while len(buffer) >= 4:
        short = buffer[0] & 0x3F
        header = 3 if short else 4
        total = header + (short or buffer[3]) + 1
        if not buffer[0] & 0x80:
            del buffer[0]
            continue
        if len(buffer) < total:
            return None
        frame = bytes(buffer[:total])
        if checksum(frame[:-1]) != frame[-1]:
            del buffer[0]
            continue
        del buffer[:total]
        return frame[1], frame[2], frame[header:-1]
    return None


def respond(payload):
    # KWP2000 readEcuIdentification: BMW part number 7654321, then plausible
    # BCD and ASCII filler for the remaining identification fields.
    if payload[:2] == b"\x1a\x80":
        return b"\x5a\x80" + bytes.fromhex("00000765432101234567890120061231") + b"\x00" * 16
    return bytes([0x7F, payload[0], 0x11])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--link", required=True, help="symlink to create for the pty")
    parser.add_argument("--log", required=True)
    parser.add_argument("--ecu", type=lambda value: int(value, 0), default=0x12)
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: exit(0))

    master, slave = os.openpty()
    tty.setraw(slave)
    os.symlink(os.ttyname(slave), args.link)
    buffer = bytearray()
    with open(args.log, "w", buffering=1) as log:
        while True:
            data = os.read(master, 4096)
            os.write(master, data)  # K-line style echo of the cable
            log.write(json.dumps({"rx": data.hex()}) + "\n")
            buffer += data
            while (frame := take_telegram(buffer)) is not None:
                target, source, payload = frame
                # 0xEF is the KWP functional address.
                if target not in (args.ecu, 0xEF, 0xDF):
                    continue
                reply = telegram(source, args.ecu, respond(payload))
                time.sleep(0.005)
                os.write(master, reply)
                log.write(json.dumps({"tx": reply.hex()}) + "\n")


if __name__ == "__main__":
    main()
