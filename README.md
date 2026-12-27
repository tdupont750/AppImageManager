# aim: App Image Manager

Run AppImages in a sandbox, without thinking about it.

`aim.sh` unpacks an AppImage and runs it under [bubblewrap](https://github.com/containers/bubblewrap). Each app gets its own persistent storage, no access to your home directory, and no network unless you allow it. Apps you trust can also be added unsandboxed.

![App Image Manager](images/AppImageManager_small.png)

> **Status: early.** Tested only with a synthetic AppImage in a container, not with real apps, Wayland, audio or GPU. Do not rely on it for isolation until you have verified it on your system.

## Why use aim?

1. An AppImage is a program from the internet with your full privileges. Run it in a box instead.
2. Apps install, update and roll back like normal apps, get a menu entry, and keep their data in one folder per app.
3. Everything is denied by default: home, network, D-Bus, X11. Allow only what an app needs.
4. aim is one Bash script. No packages, daemons or runtimes. Read it, change it.

## Requirements

- Linux, bash, coreutils, diffutils
- `bwrap` (package `bubblewrap`), not needed for unsandboxed apps
- `flock` (package `util-linux`)
- `unsquashfs` (package `squashfs-tools`)

## Getting started

```bash
# Make the script executable, and optionally type `aim` instead of ./aim.sh
chmod +x aim.sh
./aim.sh --add-alias && source ~/.bashrc

# Install an AppImage in the sandbox (also adds a menu entry)
aim add bwrap ~/Downloads/Editor.AppImage

# Run it, or start it from your application menu
aim run editor

# Allow network access for this run, or save it for later runs
aim run editor --net
aim config set editor net yes

# Later
aim update ~/Downloads/Editor-2.0.AppImage
aim rollback editor
aim list
aim remove app-only editor
```

`editor` is a part of the app's id; the full id (here `org.example.Editor`) works everywhere too.

## Usage

```
usage: aim.sh <command> [options]

  run [<app-id>] [-- <args>...]         Run an app
  add bwrap [<file> [<app-id>]]         Install, run in a sandbox
  add unsandboxed [<file> [<app-id>]]   Install, run with FULL ACCESS
  update [<file> [<app-id>]]            Install a new version, keep data
  rollback [<app-id>]                   Swap back to the previous version
  remove app-only [<app-id>]            Delete the app, keep its data
  remove data-only [<app-id>]           Delete data and settings, keep the app
  remove purge [<app-id>]               Delete the app and its data

  list                                  List installed apps
  status [<app-id>] [<key>]             Show the setup, or one app
  config set [<app-id>] <key> <yes|no>  Save a sandbox setting
  config reset [<app-id>] [<key>]       Forget one or all saved settings
  desktop add [<app-id>]                Add to the menu (add does it too)
  desktop remove [<app-id>]             Remove from the menu

  --add-alias, --remove-alias           Manage the shell alias "aim"
```

`aim <command> --help` explains one command and its options.

## Concepts

### Sandbox

A sandboxed app sees a read-only copy of itself, the system libraries, and its own storage. Wayland, audio and GPU are on by default; network is off. Details and the full policy: [docs/sandbox.md](docs/sandbox.md).

### Saved settings

`aim config set <app> net yes` remembers a setting for every later run, including menu entries. A `run` option overrides it for one run. See [docs/sandbox.md](docs/sandbox.md#saved-settings).

### Unsandboxed apps

Some apps do not work in a sandbox. `aim add unsandboxed` stores and runs the original file with **full access to your account**. Only for apps you trust. See [docs/unsandboxed.md](docs/unsandboxed.md).

### Storage

Everything for an app lives in `~/.var/img/<app-id>/`, set `AIM_ROOT` to change the base. Nothing in your real home is touched. See [docs/storage.md](docs/storage.md).

### Updates and rollback

`update` checks the new file before replacing anything and keeps one previous version; `rollback` swaps back. Data is not rolled back. See [docs/storage.md](docs/storage.md#updating).

### Choosing an app

Wherever an app id is expected you can give part of it, an AppImage file, or nothing (the only AppImage in the current directory). Commands that delete or grant something ask first when the app was not named in full. See [docs/commands.md](docs/commands.md#selecting-an-app).

## Documentation

- [Commands](docs/commands.md): examples, app ids, selecting an app, run options, status keys
- [Sandbox](docs/sandbox.md): policy, saved settings, security notes, limitations
- [Unsandboxed apps](docs/unsandboxed.md)
- [Storage and updates](docs/storage.md)
