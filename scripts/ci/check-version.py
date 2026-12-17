"""Check current public version fields. Archived releases keep their original versions."""
import argparse
import re
from pathlib import Path

root = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument("--site", type=Path, help="rendered multilingual site root")
site = parser.parse_args().site
manifest = (root / "cjpm.toml").read_text(encoding="utf-8")
package = manifest.split("[package]", 1)[1].split("[", 1)[0]
version = re.search(r'(?m)^\s*version\s*=\s*"(\d+\.\d+\.\d+)"', package)[1]
major, minor, _ = map(int, version.split("."))
era = f"{major}{minor}00"
errors = []


def check(path, *expected):
    path = root / path
    data = path.read_text(encoding="utf-8")
    for token in expected:
        if token not in data:
            errors.append(f"{path}: missing {token}")
    return data


check("src/version.cj", f'IGNITE_FRAMEWORK_VERSION: String = "{version}"')
check("manual/benchmark/main.cj", f'"version":"{version}"')
for path in ("README.md", "README-en.md", "README-ru.md", "manual/docs-md/Guide.md"):
    label = version if "Guide" in path else f"badge/version-{version}-"
    for repo in ("gitcode.com/cinyu/ignite-cangjie", "github.com/Celading/Ignite"):
        check(path, label, f'https://{repo}.git", branch = "ig{era}"')
for path in ("CHANGELOG.MD", "CHANGELOG-en.MD"):
    if check(path).split("### ", 1)[1].split()[0] != "v" + version:
        errors.append(f"{path}: latest release differs from {version}")
for path in ("manual/README.md", "manual/docs-md/README.md", "manual/docs-web/README.md"):
    if version not in " ".join(check(path).splitlines()[:4]):
        errors.append(f"{path}: expected {version} in introduction")
if site:
    site = site.resolve()
    check(site / "assets/js/site-config.js", f'version: "{version}"', f'era: "{era}"')
    check(site / "index.html", version)
    for lang in ("zh", "en", "ru"):
        for page in ("index.html", "docs/index.html", "docs/migration.html",
                     "docs/capabilities.html", "api/index.html", "api/config.html",
                     "api/ctx.html", "api/transport.html"):
            check(site / lang / page, version)
if errors:
    raise SystemExit("\n".join(errors))
print(f"Ignite {version} public version checks passed")
