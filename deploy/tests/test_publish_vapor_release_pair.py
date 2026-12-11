import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
PUBLISHER = REPOSITORY / "deploy/scripts/publish-vapor-release-pair.sh"
VERSION = "0.5.0-pre-alpha-0.1.6"


@unittest.skipUnless(
    os.name == "posix" and shutil.which("openssl"),
    "the release publisher is a POSIX shell entrypoint and requires OpenSSL",
)
class PublishVaporReleasePairTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vapor-release-pair-test-")
        self.root = Path(self.temporary.name)
        self.storage = self.root / "storage"
        self.updates = self.storage / "artifact"
        self.updates.mkdir(parents=True)
        self.candidate = self.root / "candidate"
        self.private_key = self.root / "private.pem"
        self.public_key = self.root / "public.pem"
        subprocess.run(
            ["openssl", "genpkey", "-algorithm", "ED25519", "-out", str(self.private_key)],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        subprocess.run(
            ["openssl", "pkey", "-in", str(self.private_key), "-pubout", "-out", str(self.public_key)],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        self.make_release("linux-x86_64")
        self.make_release("windows-x86_64")
        self.fake_bin = self.root / "fake-bin"
        self.fake_bin.mkdir()
        self.write_executable(self.fake_bin / "mountpoint", "#!/bin/sh\nexit 0\n")
        self.write_executable(
            self.fake_bin / "findmnt",
            '#!/bin/sh\nprintf "cifs //u736941.your-storagebox.de/backup\\n"\n',
        )
        self.environment = os.environ.copy()
        self.environment.update(
            {
                "PATH": f"{self.fake_bin}:{self.environment['PATH']}",
                "VAPOR_UPDATES_ROOT": str(self.updates),
                "VAPOR_STORAGE_MOUNT": str(self.storage),
                "VAPOR_ARTIFACT_STORAGE_LOCK": str(self.root / "artifact.lock"),
            }
        )

    def tearDown(self):
        self.temporary.cleanup()

    @staticmethod
    def write_executable(path, content):
        path.write_text(content)
        path.chmod(0o755)

    def make_release(self, platform):
        setup_name = "vapor-setup.exe" if platform.startswith("windows") else "vapor-setup"
        bundle = self.candidate / platform
        release = bundle / "releases" / VERSION / platform
        channel = bundle / "channels" / "stable"
        release.mkdir(parents=True)
        channel.mkdir(parents=True)
        archive = f"archive-{platform}".encode()
        setup = f"setup-{platform}".encode()
        (release / "vapor.tar.gz").write_bytes(archive)
        (release / setup_name).write_bytes(setup)
        manifest = {
            "schema": 1,
            "key_id": "test-key",
            "version": VERSION,
            "channel": "stable",
            "platform": platform,
            "minimum_updater_version": "0.1.0",
            "artifact": {
                "url": f"https://vapor.ghf-studios.site/api/updates/v1/vapor/releases/{VERSION}/{platform}/vapor.tar.gz",
                "size": len(archive),
                "sha256": hashlib.sha256(archive).hexdigest(),
            },
            "setup": {
                "url": f"https://vapor.ghf-studios.site/api/updates/v1/vapor/releases/{VERSION}/{platform}/{setup_name}",
                "size": len(setup),
                "sha256": hashlib.sha256(setup).hexdigest(),
            },
            "release_notes_url": "https://vapor.ghf-studios.site/docs/",
        }
        (release / "manifest.json").write_bytes(json.dumps(manifest, separators=(",", ":")).encode())
        signature = self.root / f"{platform}.signature"
        subprocess.run(
            [
                "openssl", "pkeyutl", "-sign", "-inkey", str(self.private_key),
                "-rawin", "-in", str(release / "manifest.json"), "-out", str(signature),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        (release / "manifest.json.sig").write_text(signature.read_bytes().hex())
        (channel / f"{platform}.version").write_text(VERSION + "\n")

    def publish(self):
        return subprocess.run(
            ["bash", str(PUBLISHER), str(self.candidate), str(self.public_key), "test-key"],
            env=self.environment,
            check=False,
            capture_output=True,
            text=True,
        )

    def test_promotes_both_platforms_with_one_active_pointer_and_allows_identical_retry(self):
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        active = self.updates / "channels/stable/active.version"
        self.assertEqual(active.read_text().strip(), VERSION)
        self.assertTrue((self.updates / "releases" / VERSION / "linux-x86_64/vapor-setup").is_file())
        self.assertTrue((self.updates / "releases" / VERSION / "windows-x86_64/vapor-setup.exe").is_file())
        self.assertEqual(self.publish().returncode, 0)

    def test_mismatched_pair_does_not_change_active_version(self):
        self.assertEqual(self.publish().returncode, 0)
        active = self.updates / "channels/stable/active.version"
        (self.candidate / "windows-x86_64/channels/stable/windows-x86_64.version").write_text(
            "0.5.0-pre-alpha-0.1.7\n"
        )
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("versions must match", result.stderr)
        self.assertEqual(active.read_text().strip(), VERSION)


if __name__ == "__main__":
    unittest.main()
