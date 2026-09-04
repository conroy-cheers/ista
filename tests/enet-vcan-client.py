#!/usr/bin/env python3
"""Probe the simulated BMW ENET endpoint and verify UDS responses."""

from __future__ import annotations

import argparse
import socket
import struct


def hsfz_packet(target: int, payload: bytes) -> bytes:
    return struct.pack(">I H B B", len(payload) + 2, 0x01, 0xF4, target) + payload


def recv_exact(connection: socket.socket, length: int) -> bytes:
    data = b""
    while len(data) < length:
        chunk = connection.recv(length - len(data))
        if not chunk:
            raise RuntimeError("unexpected end of HSFZ connection")
        data += chunk
    return data


def recv_hsfz(connection: socket.socket) -> tuple[int, int, int, bytes]:
    length, control = struct.unpack(">I H", recv_exact(connection, 6))
    body = recv_exact(connection, length)
    return control, body[0], body[1], body[2:]


def transact(
    connection: socket.socket,
    target: int,
    request: bytes,
    expected: bytes,
) -> None:
    connection.sendall(hsfz_packet(target, request))
    acknowledge = recv_hsfz(connection)
    response = recv_hsfz(connection)
    assert acknowledge == (0x02, 0xF4, target, request), acknowledge
    assert response == (0x01, target, 0xF4, expected), response


def transact_functional(
    connection: socket.socket,
    request: bytes,
    expected_sources: set[int],
) -> None:
    target = 0xDF
    connection.sendall(hsfz_packet(target, request))
    acknowledge = recv_hsfz(connection)
    assert acknowledge == (0x02, 0xF4, target, request), acknowledge
    responses = [recv_hsfz(connection) for _ in expected_sources]
    assert {response[1] for response in responses} == expected_sources, responses
    assert all(
        control == 0x01
        and destination == 0xF4
        and payload.startswith(b"\x62\xf1\x50")
        for control, _, destination, payload in responses
    ), responses


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("host", nargs="?", default="127.0.0.1")
    parser.add_argument("--vin", default="WBA3A5C5XDF352534")
    args = parser.parse_args()

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as discovery:
        discovery.settimeout(2)
        discovery.sendto(bytes.fromhex("000000000011"), (args.host, 6811))
        response, _ = discovery.recvfrom(4096)
    assert len(response) == 56, len(response)
    assert b"DIAGADR10" in response
    assert b"BMWVIN" + args.vin.encode("ascii") in response

    with socket.create_connection((args.host, 6801), timeout=2) as connection:
        connection.settimeout(2)
        transact(connection, 0x12, bytes.fromhex("1003"), bytes.fromhex("5003003201f4"))
        transact(
            connection,
            0x12,
            bytes.fromhex("22f190"),
            bytes.fromhex("62f190") + args.vin.encode("ascii"),
        )
        transact(
            connection,
            0x10,
            bytes.fromhex("223f07"),
            bytes.fromhex("623f07000410401272"),
        )
        transact(connection, 0x12, bytes.fromhex("19020c"), bytes.fromhex("5902ff"))
        transact_functional(
            connection,
            bytes.fromhex("22f150"),
            {0x10, 0x12, 0x40, 0x72},
        )

    print(
        "ENET discovery, VIN, VCM ECU inventory, and fault-memory "
        f"physical and functional UDS-over-vcan round trips passed for {args.vin}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
