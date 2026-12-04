import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
PUBLISHER = REPOSITORY / "deploy/scripts/publish-vapor-release-bundle.sh"
VERSION = "0.5.0-pre-alpha-0.1.5"
PLATFORM = "windows-x86_64"


@unittest.skipUnless(os.name != "nt" and shutil.which("openssl"), "requires POSIX and OpenSSL")
class PublishVaporReleaseBundleTests(unittest.TestCase):
    def test_publishes_schema_three_bundle_with_managed_git_and_openssh(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "bundle"
            release = bundle / "releases" / VERSION / PLATFORM
            release.mkdir(parents=True)
            pointer = bundle / "channels" / "stable" / f"{PLATFORM}.version"
            pointer.parent.mkdir(parents=True)
            pointer.write_text(VERSION + "\n", encoding="ascii")

            payloads = {
                "vapor.tar.gz": b"application archive",
                "vapor-setup.exe": b"setup executable",
                "git.tar.gz": b"managed git archive",
                "git-source.tar.gz": b"managed git source",
                "git-notices.tar.gz": b"managed git notices",
                "openssh.tar.gz": b"managed OpenSSH archive",
                "openssh-source.tar.gz": b"managed OpenSSH source",
                "openssh-notices.tar.gz": b"managed OpenSSH notices",
            }
            for name, content in payloads.items():
                (release / name).write_bytes(content)

            def asset_record(name):
                content = payloads[name]
                return {
                    "url": f"https://vapor.ghf-studios.site/api/updates/v1/vapor/releases/{VERSION}/{PLATFORM}/{name}",
                    "size": len(content),
                    "sha256": hashlib.sha256(content).hexdigest(),
                }

            manifest = {
                "schema": 3,
                "key_id": "test-release-key",
                "version": VERSION,
                "channel": "stable",
                "platform": PLATFORM,
                "minimum_updater_version": "0.5.0",
                "artifact": asset_record("vapor.tar.gz"),
                "setup": asset_record("vapor-setup.exe"),
                "release_notes_url": "https://vapor.ghf-studios.site/docs/",
                "managed_git": {
                    "version": "2.53.0",
                    "platform": PLATFORM,
                    "artifact": asset_record("git.tar.gz"),
                    "source": asset_record("git-source.tar.gz"),
                    "notices": asset_record("git-notices.tar.gz"),
                },
                "managed_openssh": {
                    "version": "10.4.0.0p1-Preview",
                    "platform": PLATFORM,
                    "artifact": asset_record("openssh.tar.gz"),
                    "source": asset_record("openssh-source.tar.gz"),
                    "notices": asset_record("openssh-notices.tar.gz"),
                },
            }
            manifest_path = release / "manifest.json"
            manifest_path.write_text(json.dumps(manifest, separators=(",", ":")) + "\n", encoding="utf-8")
            private_key = root / "private.pem"
            public_key = root / "public.pem"
            signature_raw = root / "signature.raw"
            subprocess.run(["openssl", "genpkey", "-algorithm", "ED25519", "-out", str(private_key)], check=True)
            subprocess.run(["openssl", "pkey", "-in", str(private_key), "-pubout", "-out", str(public_key)], check=True)
            subprocess.run(
                ["openssl", "pkeyutl", "-sign", "-rawin", "-inkey", str(private_key), "-in", str(manifest_path), "-out", str(signature_raw)],
                check=True,
            )
            (release / "manifest.json.sig").write_text(signature_raw.read_bytes().hex(), encoding="ascii")

            updates = root / "updates"
            environment = os.environ.copy()
            environment["VAPOR_UPDATES_ROOT"] = str(updates)
            result = subprocess.run(
                ["bash", str(PUBLISHER), str(bundle), str(public_key), "test-release-key"],
                capture_output=True,
                text=True,
                env=environment,
                check=False,
            )

            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual((updates / "channels/stable/windows-x86_64.version").read_text().strip(), VERSION)
            for name in payloads:
                self.assertEqual((updates / "releases" / VERSION / PLATFORM / name).read_bytes(), payloads[name])


if __name__ == "__main__":
    unittest.main()
