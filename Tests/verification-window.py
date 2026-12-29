"""Launch only the isolated AppKit host with a per-process language override."""
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import tempfile

mode, destination = sys.argv[1:]
language, locale, test = {
    "windows-en": ("en", "en_US", "DiffsideWindowTests"),
    "previews-ru": ("ru", "ru_RU", "DiffsideWindowTests/WindowTests/previewEvidence()"),
}[mode]

# -testLanguage alone can leave a hosted AppKit test using the system language.
# Keep __TESTROOT__ relative references intact. Never modify Xcode's own test manifest.
products = Path(".build/Xcode/Build/Products").resolve()
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
source = products / f"DiffsideHarness_Diffside_macosx{sdk}-{platform.machine()}.xctestrun"
plan = plistlib.loads(source.read_bytes())
hosts = [target for config in plan["TestConfigurations"] for target in config["TestTargets"]
         if target["BlueprintName"] == "DiffsideWindowTests"]
if len(hosts) != 1 or not hosts[0]["IsAppHostedTestBundle"]:
    raise SystemExit("Expected one AppKit test host")
hosts[0]["CommandLineArguments"] += ["-AppleLanguages", f"({language})", "-AppleLocale", locale]

with tempfile.NamedTemporaryFile(dir=products, suffix=".xctestrun") as manifest:
    plistlib.dump(plan, manifest)
    manifest.flush()
    command = ["xcodebuild", "test-without-building", "-xctestrun", manifest.name,
               "-destination", destination, "-only-testing:" + test]
    bundle = os.environ.get("DIFFSIDE_RESULT_BUNDLE")
    if bundle:
        command += ["-resultBundlePath", bundle]
    sys.exit(subprocess.call(command))
