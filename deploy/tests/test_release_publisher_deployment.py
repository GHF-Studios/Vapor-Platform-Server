from __future__ import annotations

import pathlib
import unittest


REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]


class ReleasePublisherDeploymentTests(unittest.TestCase):
    def test_normal_deploy_refreshes_an_existing_root_receiver(self) -> None:
        deploy = (REPO_ROOT / "deploy/scripts/deploy.sh").read_text(encoding="utf-8")

        self.assertIn("/usr/local/sbin/vapor-release-publish-receiver", deploy)
        self.assertIn("deploy/scripts/vapor-release-publish-receiver.sh", deploy)
        self.assertIn(
            'if [ -e "${RELEASE_PUBLISH_RECEIVER}" ] || [ -L "${RELEASE_PUBLISH_RECEIVER}" ]; then',
            deploy,
        )
        self.assertIn(
            '[ ! -f "${RELEASE_PUBLISH_RECEIVER}" ] || [ -L "${RELEASE_PUBLISH_RECEIVER}" ]',
            deploy,
        )
        install = "install -o root -g root -m 0755"
        self.assertIn(install, deploy)
        self.assertIn('"${RELEASE_PUBLISH_RECEIVER_SOURCE}" "${RELEASE_PUBLISH_RECEIVER}"', deploy)
        recovery_exit = deploy.index('echo "deploy: recovery runtime staged; restore-state-only.sh owns activation"')
        self.assertLess(recovery_exit, deploy.index(install))
        self.assertLess(
            deploy.index(install),
            deploy.index('systemctl restart vapor-platform-server.service'),
        )


if __name__ == "__main__":
    unittest.main()
