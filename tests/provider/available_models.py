# SPDX-License-Identifier: MIT
"""Print the expected model IDs for launch tests using a packaged provider."""
import json
from pathlib import Path
import subprocess
import sys

contents = Path(sys.argv[1]) / "Contents"
rows = subprocess.check_output([contents / "Helpers/UpscalerTool", "list", contents / "Resources/MFXSwitch"])
for plugin in json.loads(rows):
    if "issue" not in plugin:
        print(plugin["modelID"])
