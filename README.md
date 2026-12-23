<img src="docs/icon.png" width="96" alt="Termy icon">

# Termy

The Termius look, without the Electron. A native macOS SSH manager that idles at **22 MB of RAM**.

| | Termy | Termius |
| --- | --- | --- |
| Idle memory | **22 MB** | 200 MB+ (reported) |
| App size | **4.6 MB** | 436 MB |
| Built with | Swift and AppKit | Electron |
| Processes at idle | **1** | Several Electron helpers |
| Idle CPU | **0%** | Not measured |

That is about 95 times smaller on disk, and the download is 2 MB.

## What you get

- Host cards, tags, search and tabs, all on the keyboard
- The SSH that ships with macOS, with passwords encrypted by the Secure Enclave
- Local and serial terminals
- An optional AI chat that can run commands, asking first by default
- A [command line client](CLI.md) for macOS and Linux that shares the same host format

## Install

Download the zip from [Releases](https://github.com/whale9820/termy/releases/latest), unzip it and open Termy. It needs macOS 14 or later on Apple silicon.

The app is not notarized, so macOS blocks the first launch. Allow it under System Settings → Privacy & Security → Open Anyway.

To build it yourself with Swift 6.2 or newer and Python 3:

```sh
python3 build.py
```

Termy is not affiliated with Termius. Product names and logos belong to their owners.
