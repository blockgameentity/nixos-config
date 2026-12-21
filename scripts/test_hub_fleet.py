import base64
import importlib
import io
import json
import os
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from hub_watch import update


class FleetTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        cfg = root / "fleet.json"
        nodes = {
            name: {"speed": speed}
            for name, speed in (
                ("worker", 0.3),
                ("desktop", 1),
                ("desu", 0.78),
                ("laptop", 0.75),
            )
        }
        cfg.write_text(json.dumps({"self": "desu", "hub": "desu", "nodes": nodes}))
        with patch.dict(os.environ, HUB_CONFIG=str(cfg)):
            self.fleet = importlib.import_module("hub_fleet")
        self.fleet.ROOT = root
        self.spec = {
            "cmd": ["true"],
            "cores": 1,
            "ram": 128,
            "idle": False,
            "fast": False,
            "priority": 0,
        }
        self.host = {
            "free": 2,
            "ram": 3000,
            "gaming": False,
            "ac": True,
            "load": 0,
            "rev": "abc",
            "generation": "1",
        }

    def test_capacity(self):
        hosts = {k: self.host.copy() for k in self.fleet.NODES}
        choose = self.fleet.select_node
        self.assertEqual(choose(self.spec, hosts, set()), "worker")
        self.spec["fast"] = True
        self.assertEqual(choose(self.spec, hosts, set()), "desktop")
        hosts["desktop"]["gaming"] = True
        hosts["laptop"]["ac"] = False
        self.assertIsNone(choose(self.spec, hosts, {"worker"}))
        self.spec["idle"] = True
        hosts["worker"]["load"] = 3
        self.assertIsNone(choose(self.spec, hosts, set()))

    def test_claim_cancel_and_lease(self):
        rpc = self.fleet.rpc
        job = rpc("submit", spec=self.spec, archive="")
        self.assertIsNone(rpc("report", stats=self.host, node="desu"))
        self.assertEqual(rpc("report", stats=self.host, node="worker")["id"], job)
        self.assertIsNone(rpc("report", stats=self.host, node="desktop"))
        self.assertEqual(rpc("cancel", id=job), 1)
        self.assertFalse(
            rpc("update", id=job, node="worker", attempt=1, log="late", result=0)
        )
        job = rpc("submit", spec=self.spec, archive="")
        rpc("report", stats=self.host, node="worker")
        with patch("hub_fleet.time.time", return_value=self.fleet.time.time() + 100):
            self.assertEqual(rpc("jobs", id=job)["state"], "lost")

    def test_traversal(self):
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w:gz") as tar:
            tar.addfile(tarfile.TarInfo("../outside"))
        with self.assertRaises(ValueError):
            self.fleet.unpack(base64.b64encode(buf.getvalue()), self.fleet.ROOT)

    def test_monitor(self):
        state = {}
        for i in range(3):
            state = update(state, {"dns": False}, i)
            self.assertEqual(state["alerts"], ["dns"] if i == 2 else [])
        self.assertEqual(update(state, {"dns": True}, 4)["alerts"], [])
