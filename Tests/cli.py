import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

cli = Path(__file__).resolve().parents[1] / "termy"


def run(*args, success=True):
    result = subprocess.run([cli, "--json", *args], env=env, text=True, capture_output=True, cwd=directory)
    assert (result.returncode == 0) == success, (args, result.stderr)
    return json.loads(result.stdout if success else result.stderr)


with tempfile.TemporaryDirectory() as directory:
    env = dict(os.environ, TERMY_DATA_DIR=directory)
    file = Path(directory) / "hosts.json"
    assert run("doctor")["file"] == str(file)
    assert run("list") == run("ls") == []
    for args, text in [(["--version"], "Termy "), (["-v"], "Termy "), (["version"], "Termy "), (["--help"], "usage: termy "),
                       (["help"], "usage: termy "), (["help", "add"], "usage: termy add "), (["help", "rm"], "usage: termy delete ")]:
        assert subprocess.check_output([cli, *args], env=env, text=True).startswith(text), args
    run("add", "admin@localhost", "--password", "--dry-run")
    assert not file.exists()
    host = run("add", "admin@localhost", "--name", "alpha", "--tags", "dev,DEV, qa", "-p", "2222")
    assert file.stat().st_mode & 0o077 == 0
    assert run("tags") == ["dev", "qa"]
    assert run("list", "ADMIN", "2222", "--tag", "Dev") == [host]
    assert run("show", host["id"][:8]) == host
    key = Path(directory) / "test key"
    key.touch()
    updated = run("edit", "alpha", "--key", key, "--icon", "ubuntu")
    assert updated["auth"] == "key" and updated["icon"] == "ubuntu"
    assert str(key) in run("args", "alpha")
    assert run("edit", "alpha", "--clear-auth")["auth"] == "default"
    for args in [("edit", "alpha", "-p", "65536"), ("add", "bad host"), ("delete", "missing", "-y")]:
        before = file.read_bytes()
        assert "error" in run(*args, success=False)
        assert file.read_bytes() == before
    def execute(*args):
        return subprocess.run([cli, *args], env=env, text=True, capture_output=True, stdin=subprocess.DEVNULL, timeout=30)

    for args, text in [(["alpha"], "Enter a command"), (["alpha", "--"], "Enter a command"), (["missing", "--", "ls"], "Unknown host")]:
        result = execute("exec", *args)
        assert result.returncode == 255 and text in result.stderr and not result.stdout, (args, result)
    assert "without --json" in execute("--json", "exec", "alpha", "--", "ls").stderr
    run("add", "nobody@127.0.0.1", "--name", "closed", "-p", "1")
    result = execute("exec", "closed", "--", "tool", "--json", "--", "x")
    assert result.returncode == 255 and "Connection refused" in result.stderr, result
    hosts = json.loads(file.read_text())
    hosts[-1]["secret"] = "00000000-0000-4000-8000-000000000000"
    file.write_text(json.dumps(hosts))
    result = execute("exec", "closed", "--", "ls")
    assert result.returncode == 255 and result.stderr.startswith("termy: ") and "refused" not in result.stderr, result
    run("delete", "closed", "--yes")
    cli_args = runpy.run_path(str(cli))["ssh_args"](dict(host, key=""), "tool --json -- x")
    assert cli_args[-1] == "tool --json -- x" and "BatchMode=yes" in cli_args and "-T" in cli_args and "-tt" not in cli_args
    run("add", "localhost", "--name", "alpha")
    assert "error" in run("show", "alpha", success=False)
    run("delete", host["id"], "--yes")
    assert key.exists() and len(run("list")) == 1
    file.write_text("broken")
    run("add", "localhost", success=False)
    assert file.read_text() == "broken"
