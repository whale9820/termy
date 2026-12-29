---
name: termy
description: Default to the Termy CLI (`termy`) whenever the user refers to "Termy" or asks to list, search, inspect, add, edit, delete, connect to, or run commands on saved SSH hosts or CLI tabs. Only treat "Termy" as the Termy app codebase if the user explicitly asks to develop or modify the app itself.
---

# Termy CLI

When the user mentions "Termy" (for example, checking hosts in Termy, running a command via Termy, adding a server to Termy, or connecting with Termy), assume they mean the `termy` CLI by default. Only treat "Termy" as the Termy macOS app source repository if the user explicitly asks about the app's UI or code.

## Check installation

Verify the CLI with `command -v termy` (or check `~/.local/bin/termy` if `~/.local/bin` is not on `PATH`). Check local storage, version, tools, and credential backend without connecting to any host:

```sh
termy --json doctor
```

## Find and inspect hosts

Add `--json` to management commands for machine-readable output. Success prints one JSON value to stdout; errors exit nonzero with `{"error":"..."}` on stderr.

```sh
termy --json list
termy --json list web --tag prod
termy --json tags
termy --json show web
termy --json args web
```

`HOST` matches a label, address, `user@address:port`, full UUID, or a unique ID prefix of at least 8 characters. `ls` and `rm` are shorthands for `list` and `delete`. If a name may be ambiguous, resolve it with `termy --json list` and use its host ID.

## Run commands on a host

For non-interactive remote commands, use `termy exec`:

```sh
termy exec web -- uptime
termy exec web -- 'systemctl status nginx | head -20'
termy exec web -- 'bash -s' < deploy.sh
```

- Do not pass `--json` with `exec`.
- `exec` runs without a PTY or prompts and passes stdin, stdout, stderr, and the remote exit status straight through. Exit status `255` means Termy or SSH failed (check stderr).
- Quote `COMMAND` as a single argument whenever it contains pipes, redirects, variables, or multiple commands because it executes in the remote shell.
- Host keys must already be trusted in `~/.ssh/known_hosts`. If untrusted, ask the user to run `termy connect HOST` once in a terminal to verify the fingerprint.
- Encrypted private keys must be loaded in `ssh-agent`. On macOS, saved passwords are decrypted via the Secure Enclave through `/Applications/Termy.app`. If decryption fails or is blocked by a sandbox, report the error; the user can re-save a password from a terminal with `termy edit HOST --password`.

## Add, edit, and delete hosts

```sh
termy --json add deploy@web.example.org --name web --port 2222 --tags prod,edge --icon ubuntu --key ~/.ssh/id_ed25519 --dry-run
termy --json edit web --tags prod,api --icon debian --dry-run
termy --json delete web --yes --dry-run
```

- Icons are `debian`, `ubuntu`, and `terminal`. Pass `--tags ""` to clear tags.
- Preview changes with `--dry-run` before committing when appropriate. Only create, modify, or delete hosts within the user's request.
- Never pass a password on the command line or in environment variables. `--password` takes no value and prompts privately in a TTY; leave password entry to the user.
- Changing a password-protected host's address, user, or port requires `--password` or `--clear-auth`.
- Deleting a host removes its saved password and leaves private key files intact.

## Interactive sessions and CLI tabs

Do not pass `--json` to interactive commands (`connect`, `attach`, or `open` without `--detach`).

```sh
termy connect web
termy --json open web db --detach
termy --json sessions
termy attach 0
termy --json reconnect 1
termy --json close 1
termy --json quit --yes
```

`termy open` manages CLI tabs in its own `tmux` server (`-L termy`), independent of the Termy Mac window's live tabs.

## Storage and help

The CLI shares `~/Library/Application Support/Termy/hosts.json` with the Termy Mac app (override with `TERMY_DATA_DIR`). Run `termy --help` or `termy help COMMAND` for full syntax.
