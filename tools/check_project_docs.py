"""Check local Markdown paths, project skill routing and release metadata."""
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit

from prepare_release import metadata

ROOT = Path(__file__).resolve().parents[1]


def check(root):
    skills = root / ".agents/skills"
    index = (skills / "README.md").read_text(encoding="utf-8")
    guide = (root / ".agents/PROJECT_GUIDE.md").read_text(encoding="utf-8")
    for entry in sorted(skills.glob("*/SKILL.md")):
        name = entry.parent.name
        parts = entry.read_text(encoding="utf-8").split("---", 2)
        if (len(parts) != 3 or parts[0].strip()
                or f"name: {name}" not in parts[1].splitlines()
                or not re.search(r"^description:[ \t]+\S", parts[1], re.M)):
            yield f"{entry.relative_to(root)}: invalid name or description"
        for prefix, source in [("", index), ("skills/", guide)]:
            if f"]({prefix}{name}/SKILL.md)" not in source:
                yield f"Missing routing link: {prefix}{name}/SKILL.md"

    pages = [root / "README.md", root / ".github/copilot-instructions.md",
             *root.glob(".agents/**/*.md"), *root.glob("docs/*.md")]
    for page in sorted(pages):
        body = page.read_text(encoding="utf-8")
        for number, line in enumerate(body.splitlines(), 1):
            for href in re.findall(r"\]\(([^\s)]+)", line):
                url = urlsplit(href)
                if url.scheme or url.netloc or not url.path:
                    continue
                target = (page.parent / unquote(url.path)).resolve()
                if not target.is_relative_to(root) or not target.exists():
                    yield f"{page.relative_to(root)}:{number}: invalid path {href}"
    try:
        version, _, _ = metadata(root)
        log = (root / "CHANGELOG.md").read_text(encoding="utf-8")
        first = re.search(r"^## (\S+)", log, re.M)
        if not first or first[1] != version:
            yield "Latest CHANGELOG heading must match pubspec"
    except ValueError as error:
        yield str(error)


if __name__ == "__main__":
    errors = list(check(ROOT))
    if errors:
        raise SystemExit("\n".join(errors))
    print("Project guides, skills and release metadata OK")
