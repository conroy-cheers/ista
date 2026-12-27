#!/usr/bin/env python3
"""Minimal BMW HSFZ gateway backed by a Linux virtual CAN ISO-TP bus."""

from __future__ import annotations

import argparse
import errno
import json
import signal
import socket
import struct
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any


DISCOVERY_REQUEST = bytes.fromhex("000000000011")
TESTER_ADDRESS = 0xF4
ZGW_ADDRESS = 0x10
DEFAULT_FIXTURE = Path(__file__).with_name("fixtures") / "f30-core-diagnosis.json"


def hsfz_packet(control: int, source: int, target: int, payload: bytes = b"") -> bytes:
    return struct.pack(">I H B B", len(payload) + 2, control, source, target) + payload


def recv_exact(connection: socket.socket, length: int) -> bytes:
    chunks: list[bytes] = []
    remaining = length
    while remaining:
        chunk = connection.recv(remaining)
        if not chunk:
            raise EOFError
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def recv_hsfz(connection: socket.socket) -> tuple[int, int, int, bytes]:
    header = recv_exact(connection, 6)
    length, control = struct.unpack(">I H", header)
    if length < 2 or length > 1024 * 1024:
        raise ValueError(f"invalid HSFZ payload length: {length}")
    body = recv_exact(connection, length)
    return control, body[0], body[1], body[2:]


def generic_uds_response(request: bytes) -> bytes | None:
    if not request:
        return bytes.fromhex("7f0013")

    service = request[0]
    if service == 0x10 and len(request) >= 2:
        return bytes([0x50, request[1]]) + bytes.fromhex("003201f4")
    if service == 0x3E:
        subfunction = request[1] if len(request) >= 2 else 0
        return bytes([0x7E, subfunction])
    if service == 0x22 and len(request) >= 3:
        return None
    return None


def parse_hex_int(value: object, field: str, maximum: int) -> int:
    if not isinstance(value, str):
        raise ValueError(f"{field} must be a hexadecimal string")
    try:
        parsed = int(value, 16)
    except ValueError as error:
        raise ValueError(f"{field} is not hexadecimal: {value}") from error
    if not 0 <= parsed <= maximum:
        raise ValueError(f"{field} is outside 0..0x{maximum:x}: {value}")
    return parsed


def parse_hex_bytes(value: object, field: str, vin: str) -> bytes:
    if not isinstance(value, str):
        raise ValueError(f"{field} must be a hexadecimal string")
    expanded = value.replace("{vin_hex}", vin.encode("ascii").hex())
    try:
        return bytes.fromhex(expanded)
    except ValueError as error:
        raise ValueError(f"{field} is not valid hexadecimal data") from error


@dataclass(frozen=True)
class SimulatedEcu:
    name: str
    response_can_id: int
    responses: dict[bytes, bytes]


@dataclass(frozen=True)
class VehicleFixture:
    name: str
    vin: str
    mac: str
    tester_can_id: int
    ecus: dict[int, SimulatedEcu]

    @classmethod
    def load(
        cls,
        path: Path,
        vin_override: str | None = None,
        mac_override: str | None = None,
    ) -> "VehicleFixture":
        with path.open(encoding="utf-8") as stream:
            data: Any = json.load(stream)
        if not isinstance(data, dict) or data.get("schema") != "ista-simulated-vehicle-v1":
            raise ValueError("unsupported or missing vehicle fixture schema")

        vin = vin_override or data.get("vin")
        mac = (mac_override or data.get("mac", "")).upper()
        if not isinstance(vin, str) or len(vin) != 17 or not vin.isascii():
            raise ValueError("VIN must contain exactly 17 ASCII characters")
        if len(mac) != 12 or any(char not in "0123456789ABCDEF" for char in mac):
            raise ValueError("MAC must contain exactly 12 hexadecimal characters")

        tester_can_id = parse_hex_int(data.get("tester_can_id"), "tester_can_id", 0x1FFFFFFF)
        ecu_data = data.get("ecus")
        if not isinstance(ecu_data, dict) or not ecu_data:
            raise ValueError("vehicle fixture must define at least one ECU")

        ecus: dict[int, SimulatedEcu] = {}
        for address_text, raw_ecu in ecu_data.items():
            address = parse_hex_int(address_text, "ECU address", 0xFF)
            if not isinstance(raw_ecu, dict):
                raise ValueError(f"ECU 0x{address:02x} must be an object")
            name = raw_ecu.get("name")
            if not isinstance(name, str) or not name:
                raise ValueError(f"ECU 0x{address:02x} must have a name")
            response_can_id = parse_hex_int(
                raw_ecu.get("response_can_id"),
                f"ECU 0x{address:02x} response_can_id",
                0x1FFFFFFF,
            )
            raw_responses = raw_ecu.get("responses")
            if not isinstance(raw_responses, dict):
                raise ValueError(f"ECU 0x{address:02x} responses must be an object")
            responses = {
                parse_hex_bytes(request, f"ECU 0x{address:02x} request", vin):
                parse_hex_bytes(response, f"ECU 0x{address:02x} response", vin)
                for request, response in raw_responses.items()
            }
            ecus[address] = SimulatedEcu(name, response_can_id, responses)

        name = data.get("name", path.stem)
        if not isinstance(name, str) or not name:
            raise ValueError("vehicle fixture name must be a non-empty string")
        return cls(name, vin, mac, tester_can_id, ecus)

    def respond(self, target: int, request: bytes) -> tuple[bytes, str, bool]:
        ecu = self.ecus.get(target)
        if ecu is not None and request in ecu.responses:
            return ecu.responses[request], ecu.name, True
        generic = generic_uds_response(request)
        if generic is not None:
            return generic, ecu.name if ecu is not None else "unknown", True
        service = request[0] if request else 0
        return bytes([0x7F, service, 0x11]), ecu.name if ecu is not None else "unknown", False


class EventLog:
    def __init__(self, path: Path | None) -> None:
        self.path = path
        self.lock = threading.Lock()

    def emit(self, event: str, **fields: object) -> None:
        record = {"time": time.time(), "event": event, **fields}
        line = json.dumps(record, sort_keys=True)
        with self.lock:
            print(line, flush=True)
            if self.path is not None:
                with self.path.open("a", encoding="utf-8") as stream:
                    stream.write(line + "\n")


CAN_FRAME_STRUCT = struct.Struct("<IB3x8s")
CAN_FILTER_STRUCT = struct.Struct("<II")


def _can_raw_send_isotp(
    sender: socket.socket,
    receiver: socket.socket,
    tx_id: int,
    rx_id: int,
    payload: bytes,
) -> bytes:
    """Transmit one ISO 15765-2 message over CAN_RAW frames on vcan."""
    if len(payload) > 4095:
        raise ValueError(f"ISO-TP payload too large: {len(payload)}")

    def send_frame(sock: socket.socket, can_id: int, data: bytes) -> None:
        padded = data.ljust(8, b"\x00")
        sock.send(CAN_FRAME_STRUCT.pack(can_id, len(data), padded))

    def recv_frame(sock: socket.socket, expected_id: int) -> bytes:
        while True:
            raw = sock.recv(CAN_FRAME_STRUCT.size)
            can_id, dlc, data = CAN_FRAME_STRUCT.unpack(raw)
            if (can_id & 0x1FFFFFFF) == expected_id:
                return data[:dlc]

    if len(payload) <= 7:
        send_frame(sender, tx_id, bytes([len(payload)]) + payload)
        frame = recv_frame(receiver, tx_id)
        length = frame[0] & 0x0F
        return frame[1 : 1 + length]

    total = len(payload)
    send_frame(
        sender,
        tx_id,
        bytes([0x10 | ((total >> 8) & 0x0F), total & 0xFF]) + payload[:6],
    )
    first = recv_frame(receiver, tx_id)
    expected_len = ((first[0] & 0x0F) << 8) | first[1]
    buf = bytearray(first[2:8])
    send_frame(receiver, rx_id, bytes([0x30, 0x00, 0x00]))
    _fc = recv_frame(sender, rx_id)

    offset = 6
    seq = 1
    while offset < total:
        chunk = payload[offset : offset + 7]
        send_frame(sender, tx_id, bytes([0x20 | (seq & 0x0F)]) + chunk)
        cf = recv_frame(receiver, tx_id)
        buf.extend(cf[1 : 1 + min(7, expected_len - len(buf))])
        offset += len(chunk)
        seq = (seq + 1) & 0x0F

    return bytes(buf[:expected_len])


class VirtualVehicle:
    def __init__(self, interface: str, fixture: VehicleFixture, log: EventLog) -> None:
        self.interface = interface
        self.fixture = fixture
        self.log = log
        self.unsupported_requests = 0

    def _transact_can_raw(self, target: int, response_can_id: int, request: bytes) -> bytes:
        tester_can_id = self.fixture.tester_can_id
        gateway = socket.socket(socket.PF_CAN, socket.SOCK_RAW, socket.CAN_RAW)
        ecu = socket.socket(socket.PF_CAN, socket.SOCK_RAW, socket.CAN_RAW)
        try:
            gateway.settimeout(2)
            ecu.settimeout(2)
            gateway.setsockopt(
                socket.SOL_CAN_RAW,
                socket.CAN_RAW_FILTER,
                CAN_FILTER_STRUCT.pack(response_can_id, socket.CAN_SFF_MASK),
            )
            ecu.setsockopt(
                socket.SOL_CAN_RAW,
                socket.CAN_RAW_FILTER,
                CAN_FILTER_STRUCT.pack(tester_can_id, socket.CAN_SFF_MASK),
            )
            gateway.bind((self.interface,))
            ecu.bind((self.interface,))

            self.log.emit(
                "can-tx",
                arbitration_id=f"0x{tester_can_id:03x}",
                target=f"0x{target:02x}",
                payload=request.hex(),
            )
            ecu_request = _can_raw_send_isotp(
                gateway, ecu, tester_can_id, response_can_id, request
            )
            response, ecu_name, supported = self.fixture.respond(target, ecu_request)
            self.log.emit(
                "ecu-rx",
                arbitration_id=f"0x{tester_can_id:03x}",
                target=f"0x{target:02x}",
                ecu=ecu_name,
                payload=ecu_request.hex(),
            )
            if not supported:
                self.unsupported_requests += 1
                self.log.emit(
                    "unsupported-request",
                    target=f"0x{target:02x}",
                    ecu=ecu_name,
                    payload=ecu_request.hex(),
                    response=response.hex(),
                )
            gateway_response = _can_raw_send_isotp(
                ecu, gateway, response_can_id, tester_can_id, response
            )
            self.log.emit(
                "can-rx",
                arbitration_id=f"0x{response_can_id:03x}",
                source=f"0x{target:02x}",
                ecu=ecu_name,
                payload=gateway_response.hex(),
            )
            return gateway_response
        finally:
            gateway.close()
            ecu.close()

    def transact(self, target: int, request: bytes) -> bytes:
        ecu_definition = self.fixture.ecus.get(target)
        response_can_id = (
            ecu_definition.response_can_id if ecu_definition is not None else 0x600 + target
        )
        try:
            gateway = socket.socket(socket.PF_CAN, socket.SOCK_DGRAM, socket.CAN_ISOTP)
            ecu = socket.socket(socket.PF_CAN, socket.SOCK_DGRAM, socket.CAN_ISOTP)
        except OSError as error:
            if error.errno == errno.EPROTONOSUPPORT:
                return self._transact_can_raw(target, response_can_id, request)
            raise
        try:
            gateway.settimeout(2)
            ecu.settimeout(2)
            gateway.bind((self.interface, response_can_id, self.fixture.tester_can_id))
            ecu.bind((self.interface, self.fixture.tester_can_id, response_can_id))

            self.log.emit(
                "can-tx",
                arbitration_id=f"0x{self.fixture.tester_can_id:03x}",
                target=f"0x{target:02x}",
                payload=request.hex(),
            )
            gateway.send(request)

            ecu_request = ecu.recv(4095)
            response, ecu_name, supported = self.fixture.respond(target, ecu_request)
            self.log.emit(
                "ecu-rx",
                arbitration_id=f"0x{self.fixture.tester_can_id:03x}",
                target=f"0x{target:02x}",
                ecu=ecu_name,
                payload=ecu_request.hex(),
            )
            if not supported:
                self.unsupported_requests += 1
                self.log.emit(
                    "unsupported-request",
                    target=f"0x{target:02x}",
                    ecu=ecu_name,
                    payload=ecu_request.hex(),
                    response=response.hex(),
                )
            ecu.send(response)

            gateway_response = gateway.recv(4095)
            self.log.emit(
                "can-rx",
                arbitration_id=f"0x{response_can_id:03x}",
                source=f"0x{target:02x}",
                ecu=ecu_name,
                payload=gateway_response.hex(),
            )
            return gateway_response
        finally:
            gateway.close()
            ecu.close()

    def transact_hsfz(self, target: int, request: bytes) -> list[tuple[int, bytes]]:
        if target != 0xDF:
            return [(target, self.transact(target, request))]

        # EDIABAS uses 0xDF for functional jobs and waits for replies from the
        # individual ECUs. Returning a single synthetic 0xDF response forces
        # every functional job to expire its collection timeout. Fan the
        # request out to the fixture ECUs and preserve their physical source
        # addresses in the HSFZ replies.
        replies: list[tuple[int, bytes]] = []
        for ecu_address in sorted(self.fixture.ecus):
            response, _, supported = self.fixture.respond(ecu_address, request)
            if supported:
                replies.append((ecu_address, self.transact(ecu_address, request)))
        if replies:
            return replies
        return [(target, self.transact(target, request))]


def discovery_server(
    address: str,
    vin: str,
    mac: str,
    log: EventLog,
    stop: threading.Event,
) -> None:
    response = (
        struct.pack(">I H", 50, 0x11)
        + b"DIAGADR10BMWMAC"
        + mac.encode("ascii")
        + b"BMWVIN"
        + vin.encode("ascii")
    )
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as server:
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind((address, 6811))
        server.settimeout(0.25)
        while not stop.is_set():
            try:
                request, peer = server.recvfrom(4096)
            except TimeoutError:
                continue
            log.emit("discovery-rx", peer=peer[0], payload=request.hex())
            if request == DISCOVERY_REQUEST:
                server.sendto(response, peer)
                log.emit("discovery-tx", peer=peer[0], vin=vin, mac=mac)


def serve_connection(
    connection: socket.socket,
    peer: tuple[str, int],
    vehicle: VirtualVehicle,
    log: EventLog,
) -> None:
    with connection:
        log.emit("hsfz-connect", peer=peer[0])
        while True:
            try:
                control, source, target, payload = recv_hsfz(connection)
            except EOFError:
                return

            log.emit(
                "hsfz-rx",
                control=f"0x{control:04x}",
                source=f"0x{source:02x}",
                target=f"0x{target:02x}",
                payload=payload.hex(),
            )

            if control == 0x12:
                connection.sendall(hsfz_packet(0x02, source, target))
                continue
            if control != 0x01 or source != TESTER_ADDRESS:
                connection.sendall(hsfz_packet(0x43, 0, 0))
                continue

            connection.sendall(hsfz_packet(0x02, source, target, payload))
            for response_source, response in vehicle.transact_hsfz(target, payload):
                connection.sendall(hsfz_packet(0x01, response_source, source, response))
                log.emit(
                    "hsfz-tx",
                    source=f"0x{response_source:02x}",
                    target=f"0x{source:02x}",
                    functional=target == 0xDF,
                    payload=response.hex(),
                )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--address", default="0.0.0.0")
    parser.add_argument("--can-interface", default="vcan0")
    parser.add_argument("--vehicle-fixture", type=Path, default=DEFAULT_FIXTURE)
    parser.add_argument("--vin")
    parser.add_argument("--mac")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--log", type=Path)
    parser.add_argument("--ready-file", type=Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        fixture = VehicleFixture.load(args.vehicle_fixture, args.vin, args.mac)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        raise SystemExit(f"Invalid vehicle fixture: {error}") from error

    log = EventLog(args.log)
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    vehicle = VirtualVehicle(args.can_interface, fixture, log)
    discovery = threading.Thread(
        target=discovery_server,
        args=(args.address, fixture.vin, fixture.mac, log, stop),
        daemon=True,
    )
    discovery.start()

    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
            server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            server.bind((args.address, 6801))
            server.listen()
            server.settimeout(0.25)
            if args.ready_file is not None:
                args.ready_file.touch()
            log.emit(
                "ready",
                address=args.address,
                can_interface=args.can_interface,
                fixture=fixture.name,
                vin=fixture.vin,
            )

            while not stop.is_set():
                try:
                    connection, peer = server.accept()
                except TimeoutError:
                    continue
                try:
                    serve_connection(connection, peer, vehicle, log)
                except (ConnectionError, OSError, ValueError) as error:
                    log.emit("connection-error", error=str(error), peer=peer[0])
    finally:
        stop.set()
        if args.ready_file is not None:
            args.ready_file.unlink(missing_ok=True)
    if args.strict and vehicle.unsupported_requests:
        print(f"Unsupported diagnostic requests: {vehicle.unsupported_requests}", flush=True)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
