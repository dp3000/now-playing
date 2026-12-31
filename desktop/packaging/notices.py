"""Collect bundled dependency notices from Cargo's local sources."""
import json
from pathlib import Path
import subprocess
import sys

target, output = sys.argv[1:]
metadata = json.loads(subprocess.check_output([
    "cargo", "metadata", "--format-version", "1", "--locked", "--offline",
    "--filter-platform", target,
]))
notices = {}
for package in metadata["packages"]:
    if not package["source"]:
        continue
    root = Path(package["manifest_path"]).parent
    heading = f"{package['name']} {package['version']} ({package['license']})"
    paths = [p for p in root.iterdir() if p.name.lower().startswith(("license", "licence", "copying", "notice"))]
    if package["name"] == "epaint_default_fonts":
        paths.extend((root / "fonts").glob("*.txt"))
    contents = [p.read_text(encoding="utf-8", errors="replace") for p in sorted(paths) if p.is_file()]
    for text in contents or [package["repository"] or package["source"]]:
        notices.setdefault(text.strip(), []).append(heading)

with Path(output).open("w", encoding="utf-8") as out:
    for text, headings in notices.items():
        print(*headings, sep="\n", file=out)
        print("\n", text, "\n", sep="", file=out)
