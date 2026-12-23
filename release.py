import os
import platform
import runpy
import subprocess
import sys
from pathlib import Path

os.chdir(Path(__file__).resolve().parent)
if len(sys.argv) != 2 or not sys.argv[1].strip():
    sys.exit('usage: python3 release.py "What changed"')
notes = sys.argv[1].strip()
repo = "whale9820/termy"
app = "/Applications/Termy.app"
version = runpy.run_path("termy")["VERSION"]
tag = f"v{version}"
run = subprocess.check_call


def read(*command):
    return subprocess.check_output(command, text=True).strip()


def quiet(*command):
    return subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


run(["git", "fetch", "--quiet", "--tags", "origin"])
if read("git", "branch", "--show-current") != "main" or not quiet("git", "merge-base", "--is-ancestor", "origin/main", "HEAD"):
    sys.exit("Release from an up-to-date main branch.")
run(["git", "add", "-A"])
released = tag in read("gh", "release", "list", "--repo", repo, "--limit", "1000", "--json", "tagName", "--jq", ".[].tagName").splitlines()
if released and not quiet("git", "diff", "--cached", "--quiet", tag, "--", "Sources", "Assets", "Package.swift", "Package.resolved", "build.py", "termy"):
    sys.exit(f"{tag} is already released. Bump VERSION in termy first.")
if not released:
    run([sys.executable, "build.py"])
    run([sys.executable, "Tests/cli.py"])
    run(["codesign", "--verify", "--strict", app])
    assert read("./termy", "--version") == read(f"{app}/Contents/MacOS/Termy", "--version") == f"Termy {version}"
    archive = f".build/Termy-{version}-{platform.machine()}.zip"
    Path(archive).unlink(missing_ok=True)
    run(["ditto", "-c", "-k", "--keepParent", app, archive])
if not quiet("git", "diff", "--cached", "--quiet"):
    run(["git", "commit", "--quiet", "-m", notes])
run(["git", "push", "--quiet", "origin", "main"])
if released:
    print(f"Pushed. {tag} was already released and the app has not changed.")
else:
    run(["gh", "release", "create", tag, archive, "--repo", repo, "--target", read("git", "rev-parse", "HEAD"),
         "--title", f"Termy {version}", "--notes", notes])
