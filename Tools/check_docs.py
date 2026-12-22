#!/usr/bin/env python3
"""Fails if the documents no longer match the project.

    python3 Tools/check_docs.py

Checks that:
  * every link between documents leads to a file (and heading) that exists,
  * every file and every Swift name written in `code style` still exists,
  * AGENTS.md names every source folder, and schema.md every database migration,
  * core-api.md names every class, actor and main type (the one its file is named after) of the core,
  * the version in AGENTS.md is the one in version.properties and has a changelog section,
  * CLAUDE.md loads AGENTS.md, and AGENTS.md stays short enough to read at the start of a session.

It can't tell whether what the documents say is still true. AGENTS.md ("Keeping this guide true") lists
what to update with each kind of change.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
MAX_GUIDE_LINES = 280
# Files the documents mention that are never in the repository.
NOT_COMMITTED = {"LocalSecrets.json", "Local.xcconfig", "SHA256SUMS.txt", "iptv.sqlite", "dev-NAME.sqlite"}
FILE = re.compile(r"^[\w./*+-]*\w\.(swift|py|sh|md|yml|json|properties|xcconfig|plist|entitlements|jpg|sqlite|txt)$")
# A type, optionally with a member, or a test's name: `AppState`, `AppState.watch`, `noStreamOpensOverTheLimit`.
TYPE = re.compile(r"^[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*(\.[a-z]\w*)?(\(.*\))?$")
MEMBER = re.compile(r"^[a-z]+([A-Z][a-z0-9]*){3,}$")
# Names in code style that belong to Apple, other projects or people, not to Lumio's own code.
OUTSIDE = {"MPVKit-GPL", "WindowServer"}


def tracked():
    out = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
                         cwd=ROOT, capture_output=True, check=True).stdout.decode()
    return [f for f in out.split("\0") if f and os.path.exists(os.path.join(ROOT, f))]


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def headings(text):
    """GitHub's link names for a document's headings."""
    found = set()
    for title in re.findall(r"^#+ (.+)$", text, re.M):
        title = re.sub(r"[`*]", "", title).strip().lower()
        found.add(re.sub(r"[^\w\- ]", "", title).replace(" ", "-"))
    return found


def main():
    files = tracked()
    problems = []
    # The changelog describes the past, so old names in it are right.
    documents = [f for f in files if f.endswith(".md") and f not in ("CHANGELOG.md", "THIRD-PARTY-NOTICES.md")]
    code = "\n".join(read(f) for f in files if f.endswith((".swift", ".yml", ".sh", ".py")) and f != "Tools/check_docs.py")
    words = set(re.findall(r"\w+", code))

    for document in documents:
        text = read(document)
        prose = re.sub(r"^```.*?^```", "", text, flags=re.M | re.S)
        for target in re.findall(r"\]\(([^)\s]+)\)", prose):
            if re.match(r"[a-z]+:", target):
                continue
            path, _, heading = target.partition("#")
            full = os.path.normpath(os.path.join(os.path.dirname(document), path)) if path else document
            if not os.path.exists(os.path.join(ROOT, full)):
                problems.append(f"{document}: the link {target} leads nowhere")
            elif heading and heading not in headings(read(full)):
                problems.append(f"{document}: {full} has no heading for #{heading}")
        for name in re.findall(r"`([^`\n]+)`", prose):
            if FILE.match(name) and "*" not in name:
                if os.path.basename(name) not in NOT_COMMITTED and not any(("/" + f).endswith("/" + name) for f in files):
                    problems.append(f"{document}: there's no file {name}")
            elif name not in OUTSIDE and (TYPE.match(name) or MEMBER.match(name)):
                missing = [w for w in re.findall(r"\w+", name.split("(")[0]) if w not in words]
                if missing:
                    problems.append(f"{document}: `{name}` isn't in the code any more")

    guide = read("AGENTS.md")
    folders = {"/".join(m.groups()) for m in (re.match(r".+/Sources/([^/]+)/([^/]+)/.+\.swift$", f) for f in files) if m}
    folders |= {m.group(1) for m in (re.match(r".+/Sources/([^/]+)/[^/]+\.swift$", f) for f in files) if m}
    for folder in sorted(folders):
        if f"{folder}/`" not in guide:
            problems.append(f"AGENTS.md: \"Where things are\" doesn't mention the folder {folder}/")

    schema = read("Docs/Shared/schema.md")
    for migration in re.findall(r'registerMigration\("([^"]+)"', read("Shared/LumioCore/Sources/IPTVCore/Database/Migrations.swift")):
        if f"## Migration {migration}\n" not in schema:
            problems.append(f"Docs/Shared/schema.md: the migration {migration} isn't described")

    core = read("Docs/Shared/core-api.md")
    for file in (f for f in files if re.match(r"Shared/LumioCore/Sources/.+\.swift$", f)):
        for kind, name in re.findall(r"^public (?:final )?(struct|class|actor|enum|protocol) (\w+)", read(file), re.M):
            if (kind in ("class", "actor") or name == os.path.basename(file)[:-6]) and not re.search(rf"\b{name}\b", core):
                problems.append(f"Docs/Shared/core-api.md: {name} ({file}) isn't described")

    version = re.search(r"^MARKETING_VERSION=(\S+)", read("version.properties"), re.M).group(1)
    if f"Version in the code: **{version}**" not in guide:
        problems.append(f"AGENTS.md: \"Where things stand\" should say version {version}")
    if f"## {version} " not in read("CHANGELOG.md"):
        problems.append(f"CHANGELOG.md: no section for version {version}")

    if "@AGENTS.md" not in read("CLAUDE.md").splitlines():
        problems.append("CLAUDE.md: it should load the guide with a line saying @AGENTS.md")
    length = len(guide.splitlines())
    if length > MAX_GUIDE_LINES:
        problems.append(f"AGENTS.md: {length} lines; keep it under {MAX_GUIDE_LINES} and move details to Docs/")

    for problem in problems:
        print(problem)
    if problems:
        sys.exit(f"{len(problems)} problem(s): update the documents in the same change as the code.")
    print(f"The documents match the project ({len(documents)} checked).")


if __name__ == "__main__":
    main()
