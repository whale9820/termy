<img src="docs/icon.png" width="96" alt="Termy icon">

# Termy

A native macOS SSH manager that used **21 MB of RAM** in an idle test.

| | Termy | Termius | Ghostty |
| --- | --- | --- | --- |
| App size | **4.85 MB** | 444.08 MB | 67.30 MB |
| Download size | **2.16 MB** | 191.58 MB | 34.08 MB |
| Idle memory | **21 MB** | 544 MB | 135 MB |
| Processes at idle | **1** | 7 | 1 |
| Idle CPU | **<0.01%** | 0.71% | <0.01% |
| Built with | Swift and AppKit | Electron | Zig and Swift |

## What I put in this

- A look modeled after Termius
- Host cards, tags, search and tabs, all on the keyboard
- Passwords encrypted by Secure Enclave
- Local and serial terminals
- Splits, a quick terminal on a global shortcut, scrollback search and over 1,300 themes
- GPU rendering with Kitty graphics and keyboard support for terminal games and image viewers
- Inline PNG previews in local Claude Code replies through a bundled display mod
- An (optionally agentic) AI agent that can run commands on the server
- A [command line client](CLI.md) for macOS and Linux that share the same host format
- Updates automatically fetched from GitHub

## Claude Code images

In a local tab, ask Claude Code to put the absolute path to a PNG on its own line. Termy’s bundled mod shows up to three previews below the reply for images in the working directory or Claude’s scratchpad. It also accepts Markdown image links on their own lines. It leaves Claude’s settings alone. To start a session without the mod, run `env -u CLAUDE_CODE_PLUGIN_DIRS -u CLAUDE_CODE_FORCE_TERMINAL_IMAGES claude`.

## Install

Download the zip from [Releases](https://github.com/whale9820/termy/releases/latest), unzip it, move Termy to Applications and open it. Requires macOS 14 or later on Apple Silicon.

The app is not notarized. Allow launch under System Settings → Privacy & Security → Open Anyway.

To build it yourself and install it in Applications with Swift 6.2 or newer and Python 3:

```sh
python3 build.py
```



Termy is not affiliated with Termius. Product names and logos belong to their owners.
