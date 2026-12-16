#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.15"
# dependencies = ["cryptography>=46"]
# [tool.uv]
# required-version = ">=0.13"
# ///
"""Run with uv run scripts/tests/test_kai_backup_restore.py."""

import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import kai_backup_restore as kai


class Recovery(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.root = self.base / "kai"
        self.dest = self.base / "restored"
        self.archive = self.base / "backup.enc"
        self.manifest = self.base / "manifest.json"
        self.password = self.base / "pass"
        self.password.write_text("test secret\n")
        self.files = {
            "key": b"secret-identity!" * 4,
            "state/org/one": b"authority",
            "state/refs/one/game": b"head",
            "orgs/one/repos/game/pack": os.urandom(kai.BLOCK + 200),
            "config": b"settings",
        }
        for name, data in self.files.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        (self.root / "orgs/one/cache").mkdir()
        self.cli("backup", "--root", self.root, "--out", self.archive, "--manifest",
                 self.manifest, "--passphrase-file", self.password)

    def cli(self, *args, ok=True, password="test secret"):
        result = subprocess.run(
            [sys.executable, kai.__file__, *args], capture_output=True, text=True,
            env={**os.environ, "KAI_TEST_PASS": password},
        )
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        return result.stdout + result.stderr

    def restore(self, *extra, **kwargs):
        return self.cli("restore", "--archive", self.archive, "--manifest", self.manifest,
                        "--dest", self.dest, "--passphrase-env", "KAI_TEST_PASS", *extra, **kwargs)

    def test_round_trip_with_offline_verifier(self):
        self.dest.mkdir()
        verifier = self.base / "mirai-kai-linux-amd64"
        verifier.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$0.args"\n')
        verifier.chmod(0o700)
        output = self.restore("--verify-bin", verifier, "--max-cache-quota-gb", "1")
        self.assertIn("--cache-quota 1000000000", output)
        args = Path(str(verifier) + ".args").read_text().splitlines()
        self.assertEqual(args, ["serve", "--verify", "--root", str(self.dest)])
        raw = self.manifest.read_bytes()
        self.assertNotIn(self.files["key"], raw)
        self.assertNotIn(self.files["key"].hex().encode(), raw)
        self.assertNotIn(self.files["key"], self.archive.read_bytes())
        doc = json.loads(raw)
        self.assertEqual(kai.inventory(self.dest), doc)
        self.assertEqual((self.dest / "key").stat().st_mode & 0o777, 0o600)
        for name, data in self.files.items():
            self.assertEqual((self.dest / name).read_bytes(), data)
            self.assertEqual(doc["files"][name]["sha256"], hashlib.sha256(data).hexdigest())

    def test_backup_requires_identity_and_state_and_refuses_links(self):
        link = self.root / "link"
        link.symlink_to(self.password)
        with self.assertRaisesRegex(ValueError, "symlink"):
            kai.inventory(self.root)
        link.unlink()
        (self.root / "state").rename(self.root / "other")
        with self.assertRaisesRegex(ValueError, "state"):
            kai.inventory(self.root)
        (self.root / "key").unlink()
        with self.assertRaisesRegex(ValueError, "key"):
            kai.inventory(self.root)

    def test_wrong_passphrase_tamper_truncation_and_changed_manifest(self):
        self.assertIn("authentication failed", self.restore(ok=False, password="wrong"))
        raw = self.archive.read_bytes()
        for bad in (raw[:-1], raw[:len(kai.MAGIC) + 16 + kai.BLOCK + 16],
                    raw[:-1] + bytes([raw[-1] ^ 1])):
            self.archive.write_bytes(bad)
            self.restore(ok=False)
            self.assertFalse(self.dest.exists())
        self.archive.write_bytes(raw)
        self.manifest.write_bytes(self.manifest.read_bytes() + b" ")
        self.assertIn("authentication failed", self.restore(ok=False))
        self.assertFalse(self.dest.exists())

    def test_refuses_overwrite_and_failed_verification(self):
        self.assertIn("--cache-quota", self.restore("--max-cache-quota-gb", "50", ok=False))
        verifier = self.base / "mirai"
        verifier.write_text('#!/bin/sh\n[ "$1" = kai ] && exit 1\n')
        verifier.chmod(0o700)
        self.restore("--verify-bin", verifier, ok=False)
        self.assertFalse(self.dest.exists())
        self.dest.mkdir()
        path = self.dest / "existing"
        path.write_text("keep")
        self.assertIn("--dest", self.restore(ok=False))
        self.assertEqual(path.read_text(), "keep")

    def test_compare_all_authority_documents(self):
        after = self.base / "after"
        doc = json.loads(self.manifest.read_text())
        doc["files"]["config"]["sha256"] = "1" * 64
        after.write_text(json.dumps(doc))
        args = ("compare-heads", "--before", self.manifest, "--after", after)
        self.assertIn("2 authority documents match", self.cli(*args))
        doc["files"]["state/refs/one/game"]["sha256"] = "0" * 64
        doc["files"]["state/org/two"] = doc["files"].pop("state/org/one")
        after.write_text(json.dumps(doc))
        output = self.cli(*args, ok=False)
        for part in ("state/refs/one/game", "0" * 64, "state/org/one", "state/org/two"):
            self.assertIn(part, output)

    def test_rejects_unsafe_members_and_wrong_file_hash(self):
        for name, kind in (("../outside", tarfile.REGTYPE), ("/abs", tarfile.REGTYPE),
                           ("link", tarfile.SYMTYPE), ("wrong", tarfile.REGTYPE)):
            stream = io.BytesIO()
            with tarfile.open(fileobj=stream, mode="w") as tar:
                info = tarfile.TarInfo(name)
                info.type = kind
                tar.addfile(info)
            manifest = {"dirs": [], "files": {name: {"size": 0, "sha256": "0" * 64}}}
            stream.seek(0)
            self.dest.mkdir(exist_ok=True)
            with tarfile.open(fileobj=stream) as tar, self.assertRaises(ValueError):
                kai.verify_tar(tar, manifest, self.dest)
            self.assertFalse((self.base / "outside").exists())


if __name__ == "__main__":
    unittest.main()
