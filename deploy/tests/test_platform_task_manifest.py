import pathlib
import unittest


REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
TASK = REPOSITORY_ROOT / "tasks/platform-cargo-test.vapor"
TEST_SCRIPT = REPOSITORY_ROOT / "deploy/scripts/test.sh"


class PlatformTaskManifestTests(unittest.TestCase):
    def test_platform_cargo_test_recipe_declares_every_workspace(self) -> None:
        expected = [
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

    def test_linux_and_windows_ci_bootstrap_full_developer_role(self) -> None:
        workflow = (REPOSITORY_ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        self.assertEqual(workflow.count("dev-env install --dry-run"), 2)
        self.assertEqual(workflow.count("dev-env install\n"), 2)
        self.assertNotIn("toolchain install", workflow)

    def test_linux_vapor_operations_run_with_virtual_display(self) -> None:
        workflow = (REPOSITORY_ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")

        self.assertIn("xvfb-run -a env VAPOR_CLI=vapor bash deploy/scripts/test.sh", workflow)
        self.assertIn("xvfb-run -a vapor sdk --verbose --workspace", workflow)


if __name__ == "__main__":
    unittest.main()
