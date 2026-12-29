# Termy CLI

Run `termy --help` for commands and `termy add --help` for host options. Check the installed release with `termy --version`. `termy help`, `termy help add`, `termy version` and `-v` work too, and `ls` and `rm` are short for `list` and `delete`.

## Install

On Linux, use Python 3.9+ and OpenSSH at `/usr/bin/ssh`. Only the executable [termy](termy) is needed. From the project folder run the following commands.

```sh
install -Dm755 termy "$HOME/.local/bin/termy"
export PATH="$HOME/.local/bin:$PATH"
termy doctor
```

Keep that PATH entry in your shell profile if needed. Install tmux 3.2 or later for tabs. Saving passwords on Linux requires `secret-tool` (libsecret-tools on Debian/Ubuntu) and an unlocked Secret Service keyring on the session bus. Without one, omit `--password` and enter the password directly in OpenSSH, or choose a private key.

On macOS run `python3 build.py`, which installs Termy.app in Applications, then `make install-local`. The installed symlink points to this folder. Keep Termy.app in Applications for password storage and host changes. You can use the CLI with the GUI closed.

To teach external AI coding agents (Claude Code, Codex, Cursor, Antigravity, Gemini CLI, OpenCode, GitHub Copilot, Windsurf, and the shared `~/.agents/skills` folder) to use `termy` by default whenever you mention Termy, open Settings → Termy Skill in the Mac app to install, update, or uninstall the bundled `termy` skill.

For agentic chat in the Mac app, install and sign in to the provider CLI. Grok and Antigravity include ACP. For Codex and Claude, install Node.js with npm and run `make install-acp` in this folder. Termy finds the adapters on PATH or under `~/.local/share/termy/acp`. API connections need no adapters.

## Manage hosts

```sh
termy add deploy@web.example.org --name web --port 2222 --tags prod,edge --icon ubuntu --key ~/.ssh/id_ed25519
termy add root@db.example.org --name db --tags prod --password
termy list
termy list web --tag prod
termy list --grid
termy tags
termy show web
termy edit web --tags prod,api --icon debian
termy edit db --clear-auth
termy edit db --password
termy delete db --dry-run
```

A host can be identified by label, address, full ID or unique ID prefix of at least eight characters. Ambiguous references need a more specific identifier. Icons are `debian`, `ubuntu` and `terminal`. Edit supports `--address`, `--user`, `--port`, `--label` and all credential options. Set `--tags ""` to clear tags. Use `--password` alone for the hidden prompt. Changing a password-protected destination requires a new password or clearing the old credentials. Deleting a host leaves private key files intact.

Add, edit and delete take `--dry-run`. Append `--connect` to add or edit to save and immediately connect. Delete and quit prompt for confirmation unless given `--yes`.

## Run commands from scripts and agents

```sh
termy --json list web
termy exec web -- uptime
termy exec web -- 'systemctl status nginx | head -20'
termy exec web -- 'bash -s' < deploy.sh
```

`exec` runs one command on a saved host with no terminal and no prompts. Stdin, stdout and stderr pass straight through and the exit status is the remote command's. Status 255 means Termy or SSH failed, with the reason on stderr. The command runs in the remote shell, so quote it as one argument to keep pipes and quoting intact.

It uses the host's saved password or key. It connects only to hosts whose key is already trusted, so run `termy connect HOST` once in a terminal and check the fingerprint first. Encrypted private keys must be loaded in the SSH agent. If a saved password cannot be decrypted, Termy stops before contacting the server. Replace it from a terminal with `termy edit HOST --password`. A sandbox that blocks the Secure Enclave also blocks saved passwords.

## Connect and manage tabs

```sh
termy connect web
termy open web db --detach
termy sessions
termy attach 0
termy reconnect 1
termy close 1
termy quit
```

Use `connect` for one foreground session or `open` to start tabs and attach immediately. Check the fingerprint of a new host before accepting it. In tmux press Ctrl-B followed by N or P to switch tabs, W to pick a tab, or D to detach. An ended tab retains its output. Reconnect restarts it using current saved settings. The CLI controls its own tmux tabs. The Mac window manages its own live SSH processes.

## Shared data

Both clients read and write `~/Library/Application Support/Termy/hosts.json`. To use a mounted or custom directory, set `TERMY_DATA_DIR` in the environment of each client. Use a filesystem with working file locks and atomic renames. Switch back to the Mac app to refresh its view. The same relative path on different machines does not sync those machines. Passwords stay local and keys stay at the configured paths. Reconfigure credentials on a different machine.

On macOS, passwords are encrypted using this Mac's Secure Enclave in `~/Library/Application Support/Termy/Passwords`, independent of `TERMY_DATA_DIR`. Keep that directory private: processes with access to its files under your unlocked account can use the same hardware. If a host has no local encrypted password file, replace its saved password once using `termy edit HOST --password` or the host editor. Termy does not import older credentials.

## Scripting

Add `--json` to management commands. Success writes one JSON value to stdout. Failures return nonzero with an `{"error":"message"}` object on stderr. Interactive connections use the terminal directly. Listings return all matches. No password values or secret identifiers appear in the output.

| Command | JSON result |
| --- | --- |
| `termy --json doctor` | Version, host file, count, tool availability and keyring backend. Checks local configuration without contacting a host or unlocking the keyring. |
| `termy --json list --tag prod` | Array of public host records with IDs and auth methods |
| `termy --json tags` | Array of tag names |
| `termy --json show web` | One host record |
| `termy --json args web` | OpenSSH argument array for inspection. Saved passwords require Termy's connection flow. |
| `termy --json edit web --port 2222 --dry-run` | Proposed record with action and dry_run fields. A committed add or edit returns the saved record. |
| `termy --json delete web --yes` | Deleted host ID |
| `termy --json open web --detach` | Names of opened tabs |
| `termy --json sessions` | Array of tab numbers, names and process states |
| `termy --json close 1` | Action and tab number, also used for reconnect. Quit reports all tabs closed. |
