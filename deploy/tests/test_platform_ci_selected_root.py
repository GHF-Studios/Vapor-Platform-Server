import pathlib
import unittest


REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
WORKFLOW = REPOSITORY_ROOT / ".github/workflows/ci.yml"


class PlatformCiSelectedRootTests(unittest.TestCase):
    def require_contract(self, workflow: str, *fragments: str) -> None:
        missing = [fragment for fragment in fragments if fragment not in workflow]
        self.assertFalse(missing, f"missing workflow contract fragments: {missing!r}")

    def test_linux_ci_installs_and_clones_under_an_explicit_vapor_root(self) -> None:
        workflow = WORKFLOW.read_text(encoding="utf-8")

        self.require_contract(
            workflow,
            'vapor_root="$RUNNER_TEMP/Vapor"',
            '"$setup" install --root "$VAPOR_ROOT" --channel stable --print-root-file',
            'source_root="$VAPOR_ROOT/sources/Vapor-Platform-Server"',
        )

    def test_windows_ci_installs_and_clones_under_an_explicit_vapor_root(self) -> None:
        workflow = WORKFLOW.read_text(encoding="utf-8")

        self.require_contract(
            workflow,
            "$requestedRoot = Join-Path $env:RUNNER_TEMP 'Vapor'",
            "Invoke-VaporSetup @('install', '--root', $requestedRoot, '--channel', 'stable', '--print-root-file', $requestedRootFile)",
            '"VAPOR_ROOT=$requestedRoot"',
            "$sourceRoot = Join-Path $requestedRoot 'sources\\Vapor-Platform-Server'",
            r"$vaporHome = $vaporHome -replace '^\\\\\?\\', ''",
            "Test-Path (Join-Path $sourceRoot 'Workspace.vapor.toml')",
        )

    def test_platform_ci_has_no_legacy_or_home_derived_vapor_roots(self) -> None:
        workflow = WORKFLOW.read_text(encoding="utf-8")

        legacy_roots = (
            "$HOME/Vapor/user-data",
            "$HOME\\Vapor\\sources",
            "XDG_DATA_HOME",
            "VAPOR_USER_DATA_ROOT",
            "LOCALAPPDATA",
        )
        present = [root for root in legacy_roots if root in workflow]
        self.assertFalse(present, f"legacy Vapor roots remain in CI: {present!r}")

    def test_node_agent_package_is_written_directly_under_the_selected_root(self) -> None:
        workflow = WORKFLOW.read_text(encoding="utf-8")

        self.assertIn(
            'package_root="$VAPOR_ROOT/output/vapor-node-agent-package"', workflow
        )
        self.assertNotIn('data_root="$(dirname', workflow)


if __name__ == "__main__":
    unittest.main()
