import re
import unittest
from pathlib import Path


REPOSITORY = Path(__file__).resolve().parents[2]
PUBLISHER = REPOSITORY / "deploy/scripts/publish-vapor-release-bundle.sh"


class PublishVaporReleaseBundleSyntaxTests(unittest.TestCase):
    def test_embedded_python_blocks_parse(self):
        script = PUBLISHER.read_text(encoding="utf-8")
        blocks = re.findall(r"(?ms)^python3\s+-\s+<<'PY'\n(.*?)^PY\s*$", script)
        self.assertTrue(blocks, "publisher must contain a checked Python validation block")
        for index, block in enumerate(blocks, start=1):
            with self.subTest(block=index):
                compile(block, f"{PUBLISHER}:python-block-{index}", "exec")


if __name__ == "__main__":
    unittest.main()
