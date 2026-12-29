"""Interpret only the result bundle created for the current check."""
import json
import re
from pathlib import Path

# Independent of the selected Xcode plan. A disabled target or empty suite must
# not silently lower the standard for passing the same verification command.
SUITES = {
    "quick": ("DiffsideTests", {
        "AppearanceTests", "ClientProcessTests", "CoreTests", "FileRowTests",
        "ImageTests", "IntegrationTests", "OnboardingTests", "RangeCommentTests", "ReviewTests",
    }),
    "windows": ("DiffsideWindowTests", {"DraftNavigationTests", "WindowTests"}),
    "previews-ru": ("DiffsideWindowTests", {"WindowTests"}),
    "ui": ("DiffsideUITests", {"AutomationTests"}),
}
CLIENTS = {"codex": "IntegrationTests/codex()", "claude": "IntegrationTests/claude()"}
PROTOCOL = {"toolCatalog()", "reviewPages()", "subscriptions()", "pendingWindow()", "competingReplies()",
            "ReviewTests/discussionLifecycle()", "ReviewTests/agentReview()"}
REQUIRED = {
    "quick": {"translations(table:)", "ImageTests/imageLabels()", "CoreTests/localReviewMarks()",
              "CoreTests/incrementalReviewMarks()", "CoreTests/unverifiableLocalChanges()"},
    "windows": {"WindowTests/previewEvidence()", "WindowTests/editor()"},
    "previews-ru": {"WindowTests/previewEvidence()"},
    "ui": {"AutomationTests/onboarding()", "AutomationTests/draftAcrossTabs()"},
}


def nodes(items):
    for item in items:
        yield item
        yield from nodes(item.get("children", []))


def inspect_tests(check, tree):
    bundle, required = SUITES[check]
    bundles = [n for n in nodes(tree["testNodes"]) if n.get("name") == bundle
               and n.get("nodeType", "").lower().endswith("test bundle")]
    if len(bundles) != 1:
        return {"status": "failed", "detail": f"Expected one test bundle for {bundle}"}

    cases = {n["nodeIdentifier"]: n["result"] for n in nodes(bundles)
             if n["nodeType"] == "Test Case"}
    passed = {key for key, result in cases.items() if result == "Passed"}
    skipped = {key for key, result in cases.items() if result == "Skipped"}
    evidence = {"passedTests": len(passed), "skippedTests": len(skipped), "bundle": bundle}
    if check == "quick":
        evidence["clients"] = {name: cases.get(key, "Absent") for name, key in CLIENTS.items()}
        evidence["missingProtocolTests"] = sorted(PROTOCOL - passed)

    missing = required - {case.split("/")[0] for case in passed}
    failures = cases.keys() - passed - skipped
    evidence["missingTests"] = sorted(REQUIRED[check] - passed)
    if not passed or failures or missing or evidence["missingTests"] or evidence.get("missingProtocolTests"):
        evidence.update(status="failed", detail="Missing or failed required tests",
                        missingSuites=sorted(missing), failedTests=len(failures))
    elif skipped - set(CLIENTS.values()):
        evidence.update(status="blocked", detail="Some required tests were skipped")
    else:
        evidence.update(status="passed")
    return evidence


def screenshots(directory, language):
    captures = {}
    for test in json.loads((directory / "manifest.json").read_bytes()):
        if test["testIdentifier"] != "WindowTests/previewEvidence()":
            continue
        for attachment in test["attachments"]:
            label = attachment["suggestedHumanReadableName"]
            match = re.fullmatch(rf"labels-{language}-(Original|Preview)(?:_[\w-]+)?\.png", label)
            if not match or attachment["isAssociatedWithFailure"]:
                continue
            name = attachment["exportedFileName"]
            path = directory / name
            kind = match[1]
            if kind in captures or Path(name).name != name or path.is_symlink() or not path.is_file():
                raise ValueError("Invalid screenshot attachment")
            with path.open("rb") as png:
                if png.read(8) != b"\x89PNG\r\n\x1a\n":
                    raise ValueError("Invalid PNG")
            captures[kind] = str(path)
    if set(captures) != {"Original", "Preview"}:
        raise ValueError("Missing bilingual evidence")
    return captures


def scale_metrics(log):
    def one(pattern):
        samples = re.findall("^" + pattern + "$", log, re.MULTILINE)
        if len(samples) != 1:
            raise ValueError("Missing or repeated scale measurement")
        return samples[0]

    values = one(r"total (\d+) p50 (\d+) p95 (\d+) max (\d+) ms, peak RSS \d+ MiB")
    metrics = dict(zip(("selections", "p50Ms", "p95Ms", "maxMs"), map(int, values)))
    metrics["blankPreviews"] = int(one(r"Blank previews on selection (\d+)"))
    metrics["peakMiB"] = int(one(r"Combined filters and scroll restoration passed\. Peak app RSS (\d+) MiB"))
    if metrics["selections"] != 999 or metrics["blankPreviews"] or not metrics["peakMiB"]:
        raise ValueError("Incomplete scale run or blank preview")
    return metrics
