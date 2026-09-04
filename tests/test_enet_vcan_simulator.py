#!/usr/bin/env python3
"""Unit coverage for fixture parsing and functional HSFZ response routing."""

from __future__ import annotations

import importlib.util
import os
import sys
import unittest
from pathlib import Path


MODULE_PATH = Path(
    os.environ.get(
        "ISTA_SIMULATOR_SOURCE",
        Path(__file__).with_name("enet-vcan-simulator.py"),
    )
)
SPEC = importlib.util.spec_from_file_location("enet_vcan_simulator", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
simulator = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = simulator
SPEC.loader.exec_module(simulator)


class FunctionalRoutingTests(unittest.TestCase):
    def setUp(self) -> None:
        fixture_path = Path(
            os.environ.get(
                "ISTA_SIMULATOR_FIXTURE",
                Path(__file__).with_name("fixtures") / "f30-core-diagnosis.json",
            )
        )
        self.fixture = simulator.VehicleFixture.load(fixture_path)
        self.vehicle = simulator.VirtualVehicle(
            "unused", self.fixture, simulator.EventLog(None)
        )
        self.calls: list[tuple[int, bytes]] = []

        def transact(target: int, request: bytes) -> bytes:
            self.calls.append((target, request))
            response, _, _ = self.fixture.respond(target, request)
            return response

        self.vehicle.transact = transact

    def test_physical_request_retains_its_source(self) -> None:
        request = bytes.fromhex("22f190")
        replies = self.vehicle.transact_hsfz(0x10, request)
        self.assertEqual([source for source, _ in replies], [0x10])
        self.assertEqual(self.calls, [(0x10, request)])

    def test_functional_request_fans_out_to_supporting_ecus(self) -> None:
        request = bytes.fromhex("22f150")
        replies = self.vehicle.transact_hsfz(0xDF, request)
        self.assertEqual([source for source, _ in replies], [0x10, 0x12, 0x40, 0x72])
        self.assertEqual([target for target, _ in self.calls], [0x10, 0x12, 0x40, 0x72])

    def test_unsupported_functional_request_preserves_negative_fallback(self) -> None:
        request = bytes.fromhex("221234")
        replies = self.vehicle.transact_hsfz(0xDF, request)
        self.assertEqual([source for source, _ in replies], [0xDF])
        self.assertEqual(self.calls, [(0xDF, request)])
        self.assertEqual(replies[0][1], bytes.fromhex("7f2211"))


if __name__ == "__main__":
    unittest.main()
