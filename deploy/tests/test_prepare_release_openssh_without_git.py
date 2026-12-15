from __future__ import annotations

import json
import os
import pathlib
import shutil
import subprocess
import tarfile
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
PREPARE = REPO_ROOT / "deploy/scripts/prepare-vapor-release-bundle.sh"


def git_bash() -> str:
    if os.name != "nt":
        return "bash"
    git = pathlib.Path(shutil.which("git") or "git.exe").resolve()
    bash = git.parent.parent / "bin" / "bash.exe"
    if not bash.is_file():
        raise RuntimeError(f"Git for Windows bash was not found beside {git}")
    return str(bash)


def bash_path(path: pathlib.Path, bash: str) -> str:
    value = str(path)
    if os.name != "nt":
        return value
    git_root = pathlib.Path(bash).parent.parent
    cygpath = git_root / "usr" / "bin" / "cygpath.exe"
    return subprocess.check_output([str(cygpath), "-u", value], text=True).strip()


class PrepareReleaseOpenSshTests(unittest.TestCase):
    def test_managed_openssh_release_needs_no_git_payload(self) -> None:
        target = "x86_64-unknown-linux-gnu"
        required_runtime = (
            "vapor-entrypoint",
            "vapor",
            "vapor-installer",
            "vapor-setup",
            "vapor-gui",
            "vapor-client-service",
            "vapor-ide-host",
            "libsteam_api.so",
        )
        with tempfile.TemporaryDirectory(prefix="vapor-release-openssh-") as temporary:
            root = pathlib.Path(temporary)
            archive = root / "vapor.tar.gz"
            key = root / "release-key.pem"
            output = root / "bundle"
            product_manifest = root / "Product.vapor.toml"
            product_manifest.write_text(
                'schema = 1\n\n[product]\nname = "vapor"\norganization = "ghf-studios"\n',
                encoding="utf-8",
            )
            release_manifest = root / "Standalone-Release.vapor.toml"
            release_manifest.write_text(
                'schema = 1\n\n[release]\nproduct = "ghf-studios/vapor"\n\n'
                '[payload]\ntargets = ["x86_64-unknown-linux-gnu"]\n',
                encoding="utf-8",
            )
            with tarfile.open(archive, "w:gz") as package:
                package.add(product_manifest, arcname="Product.vapor.toml")
                package.add(release_manifest, arcname="Standalone-Release.vapor.toml")
                for name in required_runtime:
                    member = root / name
                    member.write_bytes(b"fixture")
                    package.add(member, arcname=f"bin/{target}/{name}")
            assets = []
            for name in ("openssh.tar.gz", "openssh-source.tar.gz", "openssh-notices.tar.gz"):
                path = root / name
                path.write_bytes(b"fixture " + name.encode())
                assets.append(path)

            subprocess.run(
                ["openssl", "genpkey", "-algorithm", "ED25519", "-out", str(key)],
                check=True,
                capture_output=True,
                text=True,
            )
            bash = git_bash()
            prepare_command = [
                bash,
                bash_path(PREPARE, bash),
                bash_path(archive, bash),
                "0.5.0-pre-alpha-0.1.2",
                "stable",
                "linux-x86_64",
                "0.5.0",
                "vapor-release-test",
                bash_path(key, bash),
                bash_path(output, bash),
                "https://vapor.ghf-studios.site/docs/",
                "10.6p2",
                *(bash_path(path, bash) for path in assets),
            ]
            result = subprocess.run(prepare_command, capture_output=True, text=True)
            self.assertEqual(
                result.returncode,
                0,
                f"release bundle preparation failed:\n{result.stdout}\n{result.stderr}",
            )

            release = output / "releases/0.5.0-pre-alpha-0.1.2/linux-x86_64"
            manifest = json.loads((release / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["schema"], 3)
            self.assertNotIn("managed_git", manifest)
            self.assertEqual(manifest["managed_openssh"]["version"], "10.6p2")
            self.assertTrue((release / "manifest.json.sig").is_file())


if __name__ == "__main__":
    unittest.main()
