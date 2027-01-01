<img src="docs/icon.png" width="96" alt="Termy icon">

# Termy

A native macOS SSH manager that used **21 MB of RAM** in an idle test.

| | Termy | [Termius](https://termius.com/download/macos) | [Ghostty](https://ghostty.org/download) |
| --- | --- | --- | --- |
| App size | **4.85 MB** | 444.08 MB | 67.30 MB |
| Download size | **2.16 MB** | 191.58 MB | 34.08 MB |
| Idle memory | **21 MB** | 544 MB | 135 MB |
| Processes at idle | **1** | 7 | 1 |
| Idle CPU | **<0.01%** | 0.71% | <0.01% |
| Built with | Swift and AppKit | Electron | [Zig and Swift](https://ghostty.org/docs/about) |

Termy’s app bundle is about 1/92 the size of Termius and 1/14 the size of Ghostty. Sizes use decimal MB. Termy 1.33.1 and Termius 10.4.1 are Apple Silicon builds. Ghostty 1.4.0 is universal.

I measured idle use over 30 seconds on one Mac. Termy 1.33.1 ran with the empty Hosts page rendered offscreen. Termius 10.1.0 and Ghostty 1.3.1 had open windows. Figures show median physical memory and average CPU as a percentage of one core, including app helpers and excluding shells.

## What I put in this

- A look modeled after Termius
- Host cards, tags, search and tabs, all on the keyboard
- Passwords encrypted by Secure Enclave
- Local and serial terminals
- Splits, a quick terminal on a global shortcut, scrollback search and over 1,300 themes
- GPU rendering with Kitty graphics and keyboard support for terminal games and image viewers
- An (optionally agentic) AI agent that can run commands on the server
- A [command line client](CLI.md) for macOS and Linux that share the same host format
- Updates automatically fetched from GitHub

## Install

Download the zip from [Releases](https://github.com/whale9820/termy/releases/latest), unzip it, move Termy to Applications and open it. Requires macOS 14 or later on Apple Silicon.

The app is not notarized. Allow launch under System Settings → Privacy & Security → Open Anyway.

To build it yourself and install it in Applications with Swift 6.2 or newer and Python 3:

```sh
python3 build.py
```



Termy is not affiliated with Termius. Product names and logos belong to their owners.
