import io
import os
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
RECEIVER = REPOSITORY / "deploy/scripts/vapor-release-publish-receiver.sh"


class ReleasePublisherReceiverTests(unittest.TestCase):
    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_accepts_managed_openssh_bundle_from_stdin(self):
        version = "0.5.0-pre-alpha-0.1.5"
        platform = "linux-x86_64"
        files = {
            f"channels/stable/{platform}.version": version.encode(),
            f"releases/{version}/{platform}/manifest.json": b"{}",
            f"releases/{version}/{platform}/manifest.json.sig": b"signature",
            f"releases/{version}/{platform}/vapor.tar.gz": b"payload",
            f"releases/{version}/{platform}/vapor-setup": b"setup",
            f"releases/{version}/{platform}/openssh.tar.gz": b"openssh",
            f"releases/{version}/{platform}/openssh-source.tar.gz": b"source",
            f"releases/{version}/{platform}/openssh-notices.tar.gz": b"notices",
        }
        directories = {
            "channels",
            "channels/stable",
            "releases",
            f"releases/{version}",
            f"releases/{version}/{platform}",
        }
        archive_bytes = io.BytesIO()
        with tarfile.open(fileobj=archive_bytes, mode="w:gz") as archive:
            for name in sorted(directories):
                entry = tarfile.TarInfo(name)
                entry.type = tarfile.DIRTYPE
                archive.addfile(entry)
            for name, content in files.items():
                entry = tarfile.TarInfo(name)
                entry.size = len(content)
                archive.addfile(entry, io.BytesIO(content))

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            platform_checkout = root / "platform"
            scripts = platform_checkout / "deploy/scripts"
            scripts.mkdir(parents=True)
            updates_root = root / "updates"
            public_key = root / "release-public-key.pem"
            public_key.write_text("test public key\n")
            publisher = scripts / "publish-vapor-release-bundle.sh"
            publisher.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                "bundle=$1\n"
                f"test \"$(cat \"$bundle/channels/stable/{platform}.version\")\" = \"{version}\"\n"
                f"test -s \"$bundle/releases/{version}/{platform}/vapor-setup\"\n"
                f"test -s \"$bundle/releases/{version}/{platform}/openssh-source.tar.gz\"\n"
                "echo 'publisher received validated bundle'\n"
            )
            publisher.chmod(0o755)

            fake_bin = root / "fake-bin"
            fake_bin.mkdir()
            fake_id = fake_bin / "id"
            fake_id.write_text("#!/bin/sh\necho 0\n")
            fake_id.chmod(0o755)

            environment = os.environ.copy()
            environment.update(
                {
                    "PATH": f"{fake_bin}:{environment['PATH']}",
                    "SSH_ORIGINAL_COMMAND": f"publish {platform}",
                    "VAPOR_PLATFORM_CHECKOUT": str(platform_checkout),
                    "VAPOR_RELEASE_PUBLIC_KEY": str(public_key),
                    "VAPOR_UPDATES_ROOT": str(updates_root),
                    "VAPOR_RELEASE_INCOMING_ROOT": str(root),
                }
            )
            result = subprocess.run(
                ["bash", str(RECEIVER)],
                input=archive_bytes.getvalue(),
                capture_output=True,
                env=environment,
                check=False,
            )

        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertIn(b"publisher received validated bundle", result.stdout)


if __name__ == "__main__":
    unittest.main()
