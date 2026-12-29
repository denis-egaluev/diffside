"""Interpret only the result bundle created for the current check."""

# Independent of the selected Xcode plan. A disabled target or empty suite must
# not silently lower the standard for passing the same verification command.
SUITES = {
    "quick": ("DiffsideTests", {
        "AppearanceTests", "ClientProcessTests", "CoreTests", "FileRowTests",
        "ImageTests", "IntegrationTests", "OnboardingTests", "RangeCommentTests", "ReviewTests",
    }),
    "windows": ("DiffsideWindowTests", {"DraftNavigationTests", "WindowTests"}),
    "ui": ("DiffsideUITests", {"AutomationTests"}),
}
CLIENTS = {"codex": "IntegrationTests/codex()", "claude": "IntegrationTests/claude()"}
PROTOCOL = {"toolCatalog()", "reviewPages()", "subscriptions()", "pendingWindow()",
            "ReviewTests/discussionLifecycle()", "ReviewTests/agentReview()"}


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
    if not passed or failures or missing or evidence.get("missingProtocolTests"):
        evidence.update(status="failed", detail="Missing or failed required tests",
                        missingSuites=sorted(missing), failedTests=len(failures))
    elif skipped - set(CLIENTS.values()):
        evidence.update(status="blocked", detail="Some required tests were skipped")
    else:
        evidence.update(status="passed")
    return evidence
