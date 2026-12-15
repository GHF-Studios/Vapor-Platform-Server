import pathlib
import unittest


REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
TASK = REPOSITORY_ROOT / "tasks/platform-cargo-test.vapor"
TEST_SCRIPT = REPOSITORY_ROOT / "deploy/scripts/test.sh"


class PlatformTaskManifestTests(unittest.TestCase):
    def test_platform_cargo_test_recipe_declares_every_workspace(self) -> None:
        expected = [
            "task-version 1",
            "sdk --workspace . test",
            "sdk --workspace Vapor-Homepage-Server test",
            "sdk --workspace Vapor-Docs-Server test",
            "sdk --workspace Vapor-Identity-Server test",
            "sdk --workspace Vapor-Diagnostics-Server test",
            "sdk --workspace Vapor-Registry-Server test",
            "sdk --workspace Vapor-Artifact-Server test",
            "sdk --workspace Vapor-Build-Cache-Server test",
        ]

        self.assertEqual(TASK.read_text(encoding="utf-8").splitlines(), expected)

    def test_platform_test_entrypoint_delegates_cargo_work_to_vapor_task(self) -> None:
        script = TEST_SCRIPT.read_text(encoding="utf-8")

        self.assertIn(
            '"${VAPOR_CLI}" task run platform-cargo-test --workspace "${REPO_ROOT}"',
            script,
        )
        self.assertNotIn("PACKAGES=(", script)
        self.assertNotIn('"${VAPOR_CLI}" sdk \\\n', script)


if __name__ == "__main__":
    unittest.main()
