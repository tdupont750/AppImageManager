# AppImage Manager

Easily run AppImages in a sandbox.

AppImage Manager (or `aim` for millennials) is a way to manage AppImages by "installing" them into a flatpak-like folder structure, creating Application Launcher entries, and optionally running AppImages in a sandbox using `bwrap`.

![AppImage Manager](images/AppImageManager_small.png)

## Why use aim?

1. **Safety**: AppImages can be dangerous because they run with full user permissions. Instead, run AppImages safely by using the same sandbox technology as flatpak. Everything is denied by default: home, network, D-Bus, X11. Allow only what an app needs.
2. **Convenience**: AppImages do not install into your desktop. Use aim to install, update and roll back like normal apps, get a menu entry, and keep their data in one folder per app.
3. **Simplicity**: aim is one Bash script. No packages, daemons or runtimes. Read it, change it.

## Requirements

- Linux, bash, coreutils, diffutils
- `bwrap` (package `bubblewrap`), not needed for unsandboxed apps
- `flock` (package `util-linux`)
- `unsquashfs` (package `squashfs-tools`)
- `xdg-open` (package `xdg-utils`), only for `aim explore` and `aim desktop explore`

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
  explore [<app-id>]                    Open its data in the file manager
  config set [<app-id>] <key> <yes|no>  Save a sandbox setting
  config reset [<app-id>] [<key>]       Forget one or all saved settings
  desktop add [<app-id>]                Add to the menu (add does it too)
  desktop refresh [<app-id> | --all]    Rewrite existing menu entries
  desktop remove [<app-id>]             Remove from the menu
  desktop explore                       Open the folder of the menu entries

  --add-alias, --remove-alias           Manage the shell alias "aim"
```

`aim <command> --help` explains one command and its options.

## Concepts

### Sandbox

A sandboxed app sees a read-only copy of itself, the system libraries, and its own storage. Wayland, audio and GPU are on by default; network and X11 are off. Details and the full policy: [docs/sandbox.md](docs/sandbox.md).

### Saved settings

`aim config set <app> net yes` remembers a setting for every later run, including menu entries. A `run` option overrides it for one run. See [docs/sandbox.md](docs/sandbox.md#saved-settings).

### Unsandboxed apps

Some apps do not work in a sandbox. `aim add unsandboxed` stores and runs the original file with **full access to your account**. Only for apps you trust. See [docs/unsandboxed.md](docs/unsandboxed.md).

### Storage

Everything for an app lives in `~/.var/img/<app-id>/`, set `AIM_ROOT` to change the base. Nothing in your real home is touched. See [docs/storage.md](docs/storage.md).

To open a file in a sandboxed app, copy it into `~/.var/img/<app-id>/data/` (`aim explore <app>` opens it in your file manager), then drag it onto the app from there. Files dragged from elsewhere do not open.

### Updates and rollback

`update` checks the new file before replacing anything and keeps one previous version; `rollback` swaps back. Data is not rolled back. See [docs/storage.md](docs/storage.md#updating).

### Choosing an app

Wherever an app id is expected you can give part of it, an AppImage file, or nothing (the only AppImage in the current directory). Commands that delete or grant something ask first when the app was not named in full. See [docs/commands.md](docs/commands.md#selecting-an-app).

## Documentation

- [Commands](docs/commands.md): examples, app ids, selecting an app, run options, status keys
- [Sandbox](docs/sandbox.md): policy, saved settings, security notes, limitations
- [Unsandboxed apps](docs/unsandboxed.md)
- [Storage and updates](docs/storage.md)

## License

[MIT](LICENSE)
