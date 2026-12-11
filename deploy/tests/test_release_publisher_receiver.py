import io
import os
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
RECEIVER = REPOSITORY / "deploy/scripts/vapor-release-publish-receiver.sh"
VERSION = "0.5.0-pre-alpha-0.1.6"
PLATFORMS = ("linux-x86_64", "windows-x86_64")
SETUPS = {"linux-x86_64": "vapor-setup", "windows-x86_64": "vapor-setup.exe"}


class ReleasePublisherReceiverTests(unittest.TestCase):
    def bundle(self, platform, version=VERSION, extra=None):
        setup = SETUPS[platform]
        release = f"releases/{version}/{platform}/"
        files = {
            f"channels/stable/{platform}.version": (version + "\n").encode(),
            release + "manifest.json": b"{}",
            release + "manifest.json.sig": b"a" * 128,
            release + "vapor.tar.gz": b"payload",
            release + setup: b"setup",
        }
        if extra:
            files.update({release + name: content for name, content in extra.items()})
        directories = {
            "channels",
            "channels/stable",
            "releases",
            f"releases/{version}",
            f"releases/{version}/{platform}",
        }
        return files, directories

    def run_receiver(self, platform_bundles, extra_files=None, command="publish stable-pair"):
        archive_bytes = io.BytesIO()
        with tarfile.open(fileobj=archive_bytes, mode="w:gz") as archive:
            all_files = {}
            all_directories = set()
            for platform, (files, directories) in platform_bundles.items():
                all_files.update({f"{platform}/{name}": content for name, content in files.items()})
                all_directories.update({f"{platform}/{name}" for name in directories})
                all_directories.add(platform)
            if extra_files:
                all_files.update(extra_files)
            for name in sorted(all_directories):
                entry = tarfile.TarInfo(name)
                entry.type = tarfile.DIRTYPE
                archive.addfile(entry)
            for name, content in all_files.items():
                entry = tarfile.TarInfo(name)
                entry.size = len(content)
                archive.addfile(entry, io.BytesIO(content))

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            platform_checkout = root / "platform"
            scripts = platform_checkout / "deploy/scripts"
            scripts.mkdir(parents=True)
            public_key = root / "release-public-key.pem"
            public_key.write_text("test public key\n")
            publisher = scripts / "publish-vapor-release-pair.sh"
            publisher.write_text(
                "#!/usr/bin/env bash\nset -euo pipefail\n"
                "root=$1\n"
                f"test -s \"$root/linux-x86_64/releases/{VERSION}/linux-x86_64/vapor-setup\"\n"
                f"test -s \"$root/windows-x86_64/releases/{VERSION}/windows-x86_64/vapor-setup.exe\"\n"
                "echo 'publisher received validated platform pair'\n"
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
                    "SSH_ORIGINAL_COMMAND": command,
                    "VAPOR_PLATFORM_CHECKOUT": str(platform_checkout),
                    "VAPOR_RELEASE_PUBLIC_KEY": str(public_key),
                    "VAPOR_UPDATES_ROOT": str(root / "updates"),
                    "VAPOR_RELEASE_INCOMING_ROOT": str(root),
                }
            )
            return subprocess.run(
                ["bash", str(RECEIVER)],
                input=archive_bytes.getvalue(),
                capture_output=True,
                env=environment,
                check=False,
            )

    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_passes_both_matching_signed_candidates_as_one_pair(self):
        result = self.run_receiver({p: self.bundle(p) for p in PLATFORMS})
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertIn(b"publisher received validated platform pair", result.stdout)

    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_rejects_platform_version_mismatch(self):
        bundles = {
            "linux-x86_64": self.bundle("linux-x86_64"),
            "windows-x86_64": self.bundle("windows-x86_64", "0.5.0-pre-alpha-0.1.5"),
        }
        result = self.run_receiver(bundles)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"must have the same version", result.stderr)

    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_accepts_managed_openssh_assets_for_both_platforms(self):
        trio = {
            "openssh.tar.gz": b"OpenSSH runtime archive",
            "openssh-source.tar.gz": b"OpenSSH source",
            "openssh-notices.tar.gz": b"OpenSSH notices",
        }
        bundles = {p: self.bundle(p, extra=trio) for p in PLATFORMS}
        result = self.run_receiver(bundles)
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))

    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_rejects_obsolete_git_release_asset(self):
        bundles = {p: self.bundle(p) for p in PLATFORMS}
        files, _ = bundles["linux-x86_64"]
        files[f"releases/{VERSION}/linux-x86_64/git.tar.gz"] = b"obsolete Git payload"
        result = self.run_receiver(bundles)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"unexpected release file", result.stderr)

    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_rejects_partial_openssh_asset_trio(self):
        bundles = {p: self.bundle(p) for p in PLATFORMS}
        files, _ = bundles["linux-x86_64"]
        files[f"releases/{VERSION}/linux-x86_64/openssh.tar.gz"] = b"partial"
        result = self.run_receiver(bundles)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"asset trio is incomplete", result.stderr)

    @unittest.skipIf(os.name == "nt", "the deployment receiver is a Linux shell entrypoint")
    def test_receiver_rejects_legacy_single_platform_command(self):
        result = self.run_receiver(
            {p: self.bundle(p) for p in PLATFORMS}, command="publish linux-x86_64"
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn(b"allowed command is publish stable-pair", result.stderr)


if __name__ == "__main__":
    unittest.main()
