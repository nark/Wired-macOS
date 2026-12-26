# Wired Client

[![CI](https://github.com/nark/Wired-macOS/actions/workflows/wiredsyncd-tests.yml/badge.svg)](https://github.com/nark/Wired-macOS/actions/workflows/wiredsyncd-tests.yml)
[![Swift](https://img.shields.io/badge/swift-5.0%2B-orange.svg)](https://www.swift.org)
[![Platform](https://img.shields.io/badge/platform-macOS-lightgrey)](https://github.com/nark/Wired-macOS)
[![Version](https://img.shields.io/github/v/tag/nark/Wired-macOS?sort=semver)](https://github.com/nark/Wired-macOS/tags)
[![License](https://img.shields.io/badge/license-BSD-blue.svg)](https://github.com/nark/Wired-macOS/blob/main/LICENSE)

**Wired Client** is a modern macOS client for the **Wired 3.0** protocol.

The project is currently in **beta**. It is already usable, but it is still evolving quickly. If you want the latest macOS version, always download the newest beta build from the project's [GitHub Releases](https://github.com/nark/Wired-macOS/releases).

Downloads, documentation and release notes: https://wired.read-write.fr

User documentation: https://wired.read-write.fr/docs/client/

> **Before updating:** servers up to beta 23 only accept clients of the very same version. If a server you use is still on an old version, ask its owner to upgrade it first. See [Upgrading](https://wired.read-write.fr/docs/server/upgrading/).

## Table of Contents

- [What is Wired?](#what-is-wired)
- [Why Wired Client?](#why-wired-client)
- [Screenshots](#screenshots)
- [Download](#download)
- [Main Features](#main-features)
- [About the Wired Server](#about-the-wired-server)
- [Building from Source](#building-from-source)
- [wiredsyncd](#wiredsyncd)
- [Contributing](#contributing)
- [License](#license)

## What is Wired?

**Wired** is a long-running community platform originally created as a modern alternative to Hotline. A Wired server lets you host a private space where users can:

- chat in public rooms
- exchange private messages
- post on discussion boards
- share files
- manage a community with fine-grained permissions

In the Wired 3.0 ecosystem, everything between client and server is encrypted, over a hybrid key exchange (elliptic curves and post-quantum ML-KEM-768), and the client remembers each server's identity and warns you if it changes.

## Why Wired Client?

Wired Client aims to provide a native macOS experience that feels approachable while staying true to the spirit of Wired:

- a rail for your servers on the left, each with its unread count
- for each server: Chats, Messages, Boards, Files, Administration and Info
- several windows on the same connections
- support for public chats, private messages, and broadcasts
- file transfers and folder synchronization
- favorite servers kept in the rail for quick access
- server information and identity verification
- built-in administration tools when your account has the required privileges

The repository is named `Wired-macOS`, but the main application target and product name are **Wired Client**. This may change later.

## Screenshots

### Conversations

<p align="center">
  <img src="screenshots/1-public-chat.png" alt="Public chat" width="48%">
  <img src="screenshots/2-private-messages.png" alt="Private messages" width="48%">
</p>

### Boards and files

<p align="center">
  <img src="screenshots/3-boards.png" alt="Boards" width="48%">
  <img src="screenshots/4-files.png" alt="Files" width="48%">
</p>

### Server information and administration

<p align="center">
  <img src="screenshots/5-server-infos.png" alt="Server information" width="32%">
  <img src="screenshots/6-server-settings.png" alt="Server settings" width="32%">
  <img src="screenshots/7-server-events.png" alt="Server events" width="32%">
</p>

<p align="center">
  <img src="screenshots/8-server-logs.png" alt="Server logs" width="48%">
  <img src="screenshots/9-account-permissions.png" alt="Account permissions" width="48%">
</p>

## Download

Download Wired Client from the website: https://wired.read-write.fr/downloads/

The builds are also on the project's **GitHub Releases**:

1. Open the releases page: [github.com/nark/Wired-macOS/releases](https://github.com/nark/Wired-macOS/releases)
2. Download the **latest beta** build of `Wired Client`
3. Unzip the archive if needed
4. Move the app to `/Applications`
5. Launch **Wired Client**

To update, download the new version and replace the application.

### Requirements

- macOS **14.6** or newer

## Main Features

Each feature is described in full in the [user documentation](https://wired.read-write.fr/docs/client/).

### Public chats

Join a server's public chat rooms, follow conversations live and see who is connected. A server can have several public chats. Reactions, attachments, light formatting and slash commands: see [Chats](https://wired.read-write.fr/docs/client/chats/).

### Private messages and broadcasts

Direct private conversations between users, and broadcast messages. You can also write to someone who is away: the message is sealed on your Mac for that person and waits on the server until they return. See [Messages](https://wired.read-write.fr/docs/client/messages/).

### Discussion boards

Boards are a more durable space than chat: browse topics, read threads and reply. Wired 3.0 adds reactions, server-side board search and smart boards. See [Boards](https://wired.read-write.fr/docs/client/boards/).

### File sharing

Browse shared folders, upload and download. Quick Look previews, resuming transfers and the transfers window: see [Files](https://wired.read-write.fr/docs/client/files/).

### Folder synchronization

Pair a local folder with a remote folder to keep content in sync. This is done by a separate component, `wiredsyncd`, described later in this README. See [Folder sync](https://wired.read-write.fr/docs/client/sync/).

### Favorites

Keep a server in the rail with **Add to Favorites**. A favorite can connect at startup, reconnect by itself, and carry its own nickname.

### Trackers

Find public servers in a directory and add them to your favorites. See [Trackers](https://wired.read-write.fr/docs/client/trackers/).

### Server info and trust

The client remembers each server's identity at the first connection and stops with a warning if it ever changes. The **Info** section shows the server's name, description, banner, version and file count, and also the fingerprint, the key exchange in use and whether the server proved a post-quantum identity. See [Security](https://wired.read-write.fr/docs/client/security/).

### Administration tools

If your account has the required privileges: server settings, connected user monitoring, events, logs, accounts and groups, permissions and bans, inside the same client. See [Administration](https://wired.read-write.fr/docs/client/administration/).

## About the Wired Server

Wired Client is designed to work with the **Wired 3.0** ecosystem built around **WiredSwift**.

The [WiredSwift](https://github.com/nark/WiredSwift) repository includes:

- **WiredSwift**: the Swift library used to build Wired clients
- **wired3**: the server daemon
- **Wired Server**: the macOS application for local server administration

The suite also has:

- **Wired Bot**: a bot for your server — https://github.com/nark/WiredBot
- **wire**: terminal client for Linux, the BSDs and macOS — https://github.com/nark/wire3

Wired Client interoperates with any Wired 3 server sharing the same protocol *major* version. Minor-version differences are negotiated transparently — see [`WiredSwift/COMPATIBILITY.md`](https://github.com/nark/WiredSwift/blob/main/COMPATIBILITY.md) for the policy. This holds with servers on beta 24 or later; older servers only accept clients of their own version.

In practice, a Wired server can host a private community with:

- multiple public chats
- private messages
- boards
- file sharing
- server-side search
- accounts, groups, and fine-grained permissions

If you want to install or administer a Wired server, start with https://wired.read-write.fr/docs/server/

## Building from Source

This section is for developers who want to build **Wired Client** locally.

### Requirements

- macOS
- Xcode with a macOS 14.6 compatible SDK
- Git

### Important: clone WiredSwift next to this repository

The Xcode project references **WiredSwift** as a **local package** using the path `../WiredSwift`.

To make the project open and build without changing the package reference, you should clone both repositories **side by side**:

```bash
mkdir Wired3
cd Wired3
git clone https://github.com/nark/WiredSwift.git
git clone https://github.com/nark/Wired-macOS.git
```

Your folder layout should look like this:

```text
Wired3/
├── Wired-macOS/
└── WiredSwift/
```

### Open and run the project

1. Open `Wired-macOS/Wired-macOS.xcodeproj`
2. Select the `Wired 3` scheme
3. Build and run from Xcode

The generated app product is **Wired Client**.

### Good to know

- the main app depends on the local `../WiredSwift` package
- `wiredsyncd` is included in this repository as part of the overall client stack
- the app build automatically embeds `wiredsyncd` inside the macOS app bundle

## wiredsyncd

`wiredsyncd` is the background synchronization daemon used by Wired Client for folder sync. It is intentionally separate from the GUI so sync pairs can continue running in the background.

In normal use, **Wired Client installs and manages the daemon for you automatically**, so you usually do not need to interact with it directly. Using folder sync from the application is described in [Folder sync](https://wired.read-write.fr/docs/client/sync/); what follows is for developers and for troubleshooting.

### What `wiredsyncd` does

At a high level, the daemon:

- stores sync pair configuration
- keeps local synchronization state
- stores passwords in the macOS Keychain
- communicates locally with Wired Client over a Unix socket
- runs background synchronization passes
- talks directly to the Wired server for file operations

### How it fits with Wired Client

The responsibilities are straightforward:

- **Wired Client** manages the interface, configuration, and lifecycle
- **`wiredsyncd`** performs the background sync work
- **Wired Server** remains the remote source and destination

### How files are protected

`wiredsyncd` remembers the last state that both sides had in common, and compares each side with it:

- a file is only deleted on one side if it was synchronized before, deleted on the other side, and unchanged here
- files deleted on the server go to the macOS Trash, when the disk has one
- when both sides changed, the version that is not kept stays next to the file as `name.conflict.<login>.<time>.ext`; these copies are not synchronized
- in one-way modes, files that did not come from the other side are left alone
- if the local folder is missing or was replaced by an empty one, such as the mount point of a disconnected disk, nothing is synchronized until it is back. A hidden `.wiredsync-…` file in the folder is used to recognize it

### Log

The daemon writes what it does to `~/Library/Logs/WiredSync/wiredsyncd.log`. The file is rotated at 2 MB and three older files are kept (`wiredsyncd.log.1` to `.3`), so the log never takes more than 8 MB.

Set `WIREDSYNCD_DEBUG=1` to also print every line and every protocol message on standard output.

### Running `wiredsyncd` manually

If you are working on sync support or troubleshooting a sync issue, you can also launch the daemon manually:

```bash
cd wiredsyncd
swift build
```

Then:

```bash
WIRED_SYNCD_RESOURCE_ROOT="$(pwd)/../WiredSwift/Sources/WiredSwift/Resources" \
./.build/debug/wiredsyncd
```

If you built a release binary, replace `debug` with `release`.

### Where the daemon is installed for app-managed use

When the app manages it, `wiredsyncd` is installed under:

```text
~/Library/Application Support/WiredSync/daemon/wiredsyncd
```

and loaded through a per-user LaunchAgent:

```text
~/Library/LaunchAgents/fr.read-write.wiredsyncd.plist
```

### Quick troubleshooting

If sync stops working, the first things worth checking are:

- whether the local socket exists
- the daemon logs
- the user LaunchAgent
- whether `wired.xml` is available when running the daemon manually

Useful commands:

```bash
tail -n 200 "$HOME/Library/Logs/WiredSync/wiredsyncd.log"
```

```bash
ls -l "$HOME/Library/Application Support/WiredSync/run"
```

What launchd captured from the daemon's standard output and error:

```bash
tail -n 200 "$HOME/Library/Logs/WiredSync/wiredsyncd.out.log"
```

```bash
tail -n 200 "$HOME/Library/Logs/WiredSync/wiredsyncd.err.log"
```

If you need the most direct debugging setup, it is often easiest to stop the launchd-managed version first and then run `wiredsyncd` in the foreground.

## Contributing

Issues and pull requests are welcome.

If you contribute to the macOS client, good areas to test include:

- connections to a Wired 3.0 server
- public chats and private messages
- boards
- file transfers
- sync through `wiredsyncd`
- administration views with different permission levels

## License

This project is distributed under the BSD 2-Clause license, free for personal and commercial use. See [LICENSE](LICENSE).
