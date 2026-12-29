"""Offline checks for inline local links, heading anchors and project guide paths."""
from pathlib import Path
import re
from urllib.parse import unquote

root = Path.cwd()
documents = {}
errors = []
for path in sorted([*root.glob("*.md"), *(root / "docs").rglob("*.md"),
                    *root.glob(".agents/skills/*/SKILL.md")]):
    if path.is_symlink() or path.resolve() != path or not path.is_file():
        errors.append(f"Unsupported documentation path {path.relative_to(root)!s}")
        continue
    text = re.sub(r"^```.*?^```[ \t]*$", "", path.read_text(), flags=re.M | re.S)
    documents[path] = text.splitlines()


def slug(title):
    return re.sub(r"[^\w -]", "", title.strip().lower()).replace(" ", "-")


anchors = {
    path: {slug(line.lstrip("#")) for line in lines if re.match(r"^#{1,6} ", line)}
    for path, lines in documents.items()
}
for path, lines in documents.items():
    for number, line in enumerate(lines, start=1):
        links = re.findall(r"\]\(([^)]+)\)", line)
        if path.name == "AGENTS.md":
            links.extend(re.findall(r"`((?:Sources/|MCP/|Tests/|Diffside\.xcodeproj/|Packages/|\./)[^` ]+)", line))
        for link in links:
            if re.match(r"^(?:[a-zA-Z][\w+.-]*:|//)", link):
                continue
            name, _, fragment = unquote(link).partition("#")
            target = (path.parent / name).resolve() if name else path
            if (root not in target.parents or not target.exists()
                    or (fragment and fragment not in anchors.get(target, set()))):
                errors.append(f"{path.relative_to(root)}:{number} · check local reference {link!r}")

if errors:
    raise SystemExit("\n".join(errors))
print(f"Verified local references in {len(documents)} Markdown files")
