<img src="docs/icon.png" width="96" alt="Termy icon">

# Termy

A native macOS SSH manager that idles at **23 MB of RAM**.

| | Termy | Termius |
| --- | --- | --- |
| Idle memory | **23 MB** | 200 MB+ (reported) |
| App size | **4.6 MB** | 436 MB |
| Built with | Swift and AppKit | Electron |
| Processes at idle | **1** | Several Electron helpers |
| Idle CPU | **0%** | Not measured |

About 95 times smaller on disk and the download is 2 MB.

## What I put in this

- A look modeled after Termius
- Host cards, tags, search and tabs, all on the keyboard
- Passwords encrypted by Secure Enclave
- Local and serial terminals
- Splits, a quick terminal on a global shortcut, scrollback search and over 1,300 themes
- GPU rendering with Kitty graphics and keyboard support for terminal games and image viewers
- An (optionally agentic) AI agent that can run commands on the server
- A [command line client](CLI.md) for macOS and Linux that share the same host format
- Updates from GitHub, installed only when you say yes

## Install

Download the zip from [Releases](https://github.com/whale9820/termy/releases/latest), unzip it, move Termy to Applications and open it. Requires macOS 14 or later on Apple Silicon.

The app is not notarized. Allow launch under System Settings → Privacy & Security → Open Anyway.

To build it yourself and install it in Applications with Swift 6.2 or newer and Python 3:

```sh
python3 build.py
```



Termy is not affiliated with Termius. Product names and logos belong to their owners.
