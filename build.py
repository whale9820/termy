import os
import plistlib
import runpy
import shutil
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from zipfile import ZipFile

os.chdir(Path(__file__).resolve().parent)
version = runpy.run_path("termy")["VERSION"]
run = subprocess.check_call
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
Path(".build").mkdir(exist_ok=True)
checks = [f"Sources/Termy/{name}.swift" for name in ("Host", "Views", "HostFields", "Inspector", "AgentHarness", "Chat", "EffortCatalog", "Subscription", "ACP", "AgentSession", "SkillInstaller", "ChatSettingsView", "Theme", "Updater")]
shutil.copy("Assets/ModelEfforts.json", ".build")
shutil.copy("Assets/TermySkill.md", ".build")
with ZipFile(".build/ClaudeImages.zip", "w") as plugin:
    for name in (".claude-plugin/plugin.json", "hooks/hooks.json", "hooks/images.js"):
        plugin.write(Path("Assets/ClaudeImages") / name, name)
with ThreadPoolExecutor() as pool:
    checked = pool.submit(lambda: (run(["swiftc", *checks, "Tests/main.swift", "-o", ".build/check"]), run([".build/check"])))
    run(["swift", "build", "-c", "release", "-Xswiftc", "-Osize",
         *[flag for value in ("-platform_version", "macos", "14.0", sdk) for flag in ("-Xlinker", value)]])
    checked.result()
sources = [path for path in Path("Sources/Termy").glob("*.swift") if path.name != "main.swift"]
run(["swiftc", "-swift-version", "5", "-parse-as-library", "-module-name", "AppCheck", "-I", ".build/release", "-I", ".build/release/Modules", *sources,
     "Tests/app.swift", *Path(".build/release").glob("SwiftTerm.o"), *Path(".build/release/SwiftTerm.build").glob("*.o"), "-o", ".build/app-check"])
run([".build/app-check"])
app = Path(".build/Termy.app")
contents = app / "Contents"
if app.exists():
    shutil.rmtree(app)
binary = contents / "MacOS/Termy"
binary.parent.mkdir(parents=True)
shutil.copy(".build/release/Termy", binary)
run(["strip", "-x", binary])
resources = contents / "Resources"
shutil.copytree("Assets", resources, ignore=shutil.ignore_patterns("ClaudeImages"))
shutil.copy(".build/ClaudeImages.zip", resources)
shutil.copy(".build/checkouts/SwiftTerm/LICENSE", resources / "SwiftTerm-LICENSE.txt")
info = dict(CFBundleName="Termy", CFBundleExecutable="Termy", CFBundleIconFile="Termy",
            CFBundleIdentifier="app.termy.ssh", CFBundlePackageType="APPL",
            CFBundleShortVersionString=version, CFBundleVersion=version,
            NSHighResolutionCapable=True, LSMinimumSystemVersion="14.0")
(contents / "Info.plist").write_bytes(plistlib.dumps(info))
run(["codesign", "--force", "--sign", "-", app])
run(["codesign", "--verify", "--strict", app])
destination = Path("/Applications/Termy.app")
backups = Path(".build/previous")
backups.mkdir(exist_ok=True)
for backup in backups.glob("*.app"):
    process = subprocess.run(["/usr/sbin/lsof", "-t", backup / "Contents/MacOS/Termy"], stdout=subprocess.DEVNULL)
    if process.returncode == 1:
        shutil.rmtree(backup)
if destination.exists():
    shutil.move(destination, backups / f"{destination.stat().st_ino}.app")
shutil.move(app, destination)
print(destination)
