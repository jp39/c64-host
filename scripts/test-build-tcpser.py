#!/usr/bin/env python3
"""Exercise tcpser provisioning with disposable roots and a local source seed.

Run ./scripts/build-tcpser.sh first. No network or modem listeners are used.
"""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
SEED = ROOT / "vendor/tcpser"
SCRIPT = ROOT / "scripts/build-tcpser.sh"


def run(*args, **kwargs):
    return subprocess.run(
        args, check=True, capture_output=True, text=True, **kwargs
    )


class TcpserBuildTest(unittest.TestCase):
    def test_build_lifecycle(self):
        self.assertTrue((SEED / ".git").is_dir(),
                        "Run ./scripts/build-tcpser.sh first")

        with tempfile.TemporaryDirectory(prefix="tcpser-build-") as temp:
            root = Path(temp)
            scripts = root / "scripts"
            scripts.mkdir()
            shutil.copy2(SCRIPT, scripts / SCRIPT.name)

            # Redirect the pinned upstream fetch to the already provisioned
            # local repository. No test needs internet access.
            env = dict(os.environ)
            env.update({
                "GIT_CONFIG_COUNT": "1",
                "GIT_CONFIG_KEY_0": f"url.{SEED}.insteadOf",
                "GIT_CONFIG_VALUE_0": "https://github.com/go4retro/tcpser.git",
            })
            build = ["bash", str(scripts / SCRIPT.name)]
            source = root / "vendor/tcpser"
            output = root / ".tools/tcpser"

            run(*build, env=env)

            # The first build publishes a working program, upstream notice,
            # and the exact checkout revision without changing this repo.
            version = run(str(output / "tcpser"), "-V")
            self.assertIn("TCPSER", version.stdout + version.stderr)
            revision = run("git", "-C", str(source), "rev-parse", "HEAD")
            self.assertEqual((output / "source-revision.txt").read_text(),
                             revision.stdout)
            self.assertEqual((output / "README.md").read_bytes(),
                             (source / "README.md").read_bytes())

            # An existing checkout rebuilds without contacting its remote.
            run("git", "-C", str(source), "remote", "set-url", "origin",
                str(root / "nonexistent-remote"))
            run(*build, env=env)
            before = {p.name: hashlib.sha256(p.read_bytes()).digest()
                      for p in output.iterdir()}

            def refused(message):
                result = subprocess.run(build, env=env, capture_output=True,
                                        text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                after = {p.name: hashlib.sha256(p.read_bytes()).digest()
                         for p in output.iterdir()}
                self.assertEqual(before, after)

            # Local edits must survive rejection; no existing installation
            # is replaced on a source check or compiler failure.
            readme = source / "README.md"
            original = readme.read_bytes()
            readme.write_bytes(original + b"\nlocal edit\n")

            refused("Modified tcpser checkout")
            self.assertTrue(readme.read_bytes().endswith(b"local edit\n"))

            readme.write_bytes(original)
            run("git", "-C", str(source), "-c", "user.name=Build Test",
                "-c", "user.email=test@example.invalid", "commit",
                "--allow-empty", "-m", "Unexpected revision")

            refused("Unexpected tcpser checkout")

            run("git", "-C", str(source), "checkout", "--detach",
                revision.stdout.strip())
            env["CC"] = str(root / "missing-compiler")

            refused("missing-compiler")


if __name__ == "__main__":
    unittest.main()
