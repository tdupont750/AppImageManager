# aim: App Image Manager

`aim.sh` runs untrusted AppImages in a [bubblewrap](https://github.com/containers/bubblewrap) sandbox. Each app gets its own persistent storage, no access to your home directory, and no network unless you allow it. Apps you trust can also be [added unsandboxed](#unsandboxed-apps).

> **Status: early.** Tested only with a synthetic AppImage in a container, not with real apps, Wayland, audio or GPU. Do not rely on it for isolation until you have verified it on your system.

## Requirements

- Linux, bash, coreutils, diffutils
- `bwrap` (package `bubblewrap`), not needed for unsandboxed apps
- `flock` (package `util-linux`)
- `unsquashfs` (package `squashfs-tools`): optional, but see the warning under [Security notes](#security-notes)

## Usage

```bash
./aim.sh add ~/Downloads/Editor.AppImage                       # app id from metadata
./aim.sh add ~/Downloads/Editor.AppImage org.example.Editor    # explicit app id
./aim.sh add --unsandboxed ~/Downloads/Editor.AppImage         # no sandbox, see below
./aim.sh run org.example.Editor
./aim.sh run org.example.Editor --net -- file.txt   # args after -- go to the app
./aim.sh update ~/Downloads/Editor-2.0.AppImage       # asks first, -y to skip
./aim.sh rollback org.example.Editor                 # back to the previous version
./aim.sh list
./aim.sh status                                       # setup and all apps
./aim.sh status org.example.Editor                    # one app and its sandbox settings
./aim.sh config set org.example.Editor net yes        # save a setting for later runs
./aim.sh config reset org.example.Editor net          # forget it
./aim.sh remove org.example.Editor                  # keeps app data
./aim.sh remove org.example.Editor --purge-data     # deletes everything, asks first
```

To start an app from the application menu (KDE and other desktops):

```bash
./aim.sh desktop add org.example.Editor       # add it, or refresh its entry
./aim.sh desktop remove org.example.Editor    # remove it again
```

The entry runs the app with its [saved settings](#saved-settings), so use `config set` to change what it may access. `update` and `rollback` refresh the entry, `remove` deletes it. If you move the script, run `desktop add` again. The paths of the script and of the storage directory may contain only ASCII letters, digits, spaces and `_./@+,:~-`.

To type `aim` instead of the script's path:

```bash
./aim.sh --add-alias       # adds a marked line to ~/.bashrc and ~/.zshrc, asks for each
./aim.sh --remove-alias    # removes it again
```

These edit only startup files that already exist. If you move the script, run both again, removing first.

Apart from temporary files, the only things written outside the storage directory are this alias and menu entries (`~/.local/share/applications/aim-<app-id>.desktop`, or under `XDG_DATA_HOME`).

App ids are reverse-DNS style; letters, digits, `.`, `_` and `-` are allowed. If you omit the id, `add` and `update` show the one they pick, using the first of these that works:

1. The AppStream `<id>` in the image's metainfo
2. The name of its `.desktop` file, as `local.<name>` if it is not reverse-DNS
3. The AppImage file name without version and architecture, as `local.<name>`

The AppImage controls this metadata, so it could claim another app's id. For that reason `add` refuses a derived id that already has data; pass the id explicitly to reuse the data. `update` asks for confirmation instead.

`run` options:

| Option | Effect |
|---|---|
| `--net`, `--no-net` | Network access (default: no) |
| `--wayland`, `--no-wayland` | Wayland socket (default: yes) |
| `--audio`, `--no-audio` | PipeWire and PulseAudio sockets (default: yes) |
| `--gpu`, `--no-gpu` | `/dev/dri` and related `/sys` paths (default: yes) |
| `--clear-cache` | Empty the app's cache before starting |
| `--dry-run` | Print the `bwrap` command instead of running it; changes nothing on disk |
| `--gui-errors` | Also show aim's own errors with `kdialog` or `notify-send`. Used by menu entries; errors of the app itself go to the journal |

Options go after the command. Unknown options and extra arguments are errors (exit status 2), and nothing is changed. `-h` or `--help` works after any command.

`status <app-id> <key>` prints a single value for use in scripts. Keys: `dir`, `installed`, `sandbox`, `rollback`, `desktop`, `net`, `wayland`, `audio`, `gpu`. All but `dir` are `yes` or `no`; the last four are what `run` uses without options, and are an error for unsandboxed apps. `sandbox` is an error if the app is not installed.

### Saved settings

`config set <app-id> <key> <yes|no>` saves `net`, `wayland`, `audio` or `gpu` for one app. A `run` option overrides the saved setting for that run, and a saved setting overrides the default. `status <app-id>` shows the result and where each value comes from.

- **`net yes` gives the app network access on every run.** `run` prints a line when that happens.
- `update` and `rollback` keep saved settings, so a new version gets them too. `update` lists them before asking.
- `remove` forgets a saved `net`, so nothing added under that id later inherits network access. It keeps the others.
- If a saved setting is damaged, `run` refuses to start until you `config reset` it.

## Unsandboxed apps

`add --unsandboxed <file> [<app-id>]` stores the original AppImage and `run` starts it directly, as if you had started the file yourself. **It gets full access to your account: files, network, D-Bus, X11, everything.** Use it only for apps you trust that do not work in the sandbox.

- `add` and `update` pick an app-id as usual if you give none. A file can claim the id of any unsandboxed app to get its full access, so check the app and file that `update` shows before you agree. `update --yes` does not ask, and therefore requires the id.
- `update`, `rollback`, `desktop` and `remove` work as usual. `update` never changes the mode; to switch, `remove` the app and `add` it again. `status` shows the mode.
- Sandbox options, `--clear-cache` and `config set` are errors. Several instances can run at once.
- The app keeps its data in your real home directory. `remove` does not delete that, not even with `--purge-data`.
- Most AppImages need FUSE to start, older ones the library `libfuse.so.2`. If it is missing, try `APPIMAGE_EXTRACT_AND_RUN=1 ./aim.sh run <app-id>`, which starts more slowly.
- If an app updates itself, aim does not ask, and `rollback` returns to the version before the last `aim.sh update`.
- `add`, `update` and `desktop add` never execute the image of an unsandboxed app. One exception: without `unsquashfs`, `update` without an app-id recognizes an unsandboxed app only by the file name. If that does not match, it treats the file as sandboxed and [executes it to extract it](#security-notes). Pass the app-id to avoid that.
- Without `unsquashfs`, they cannot read the metadata: the app-id then comes from the file name, and the menu entry gets a generic name and icon.

## Updating

`update` extracts and checks the new file first, so a broken download leaves the installed version alone. It keeps config and data, and keeps one previous version for `rollback`. A running app stays on its version until you restart it. Updating to the version already installed does nothing. Do not update twice while it is running: the second update deletes the version in use.

- If you added the app under an id of your own, pass that id to `update` too (see `list`).
- `update` warns if the two versions' metadata name different apps. This catches mistakes, not attacks: metadata can be faked. Only update from a source you trust as much as the original.
- `rollback` swaps the two versions, so running it again undoes it. It does **not** restore config or data: if the new version converted them, the old one may not be able to read them. Copy the app's storage directory first if that matters.

## Storage

Everything for an app lives in `~/.var/img/<app-id>/`. Set `AIM_ROOT` to use a different base directory. Flatpak's `~/.var/app/` is never touched.

| Directory | In the sandbox | Lifetime |
|---|---|---|
| `app` | `/app` (read-only). For an unsandboxed app, this is the AppImage file itself | Until `remove` |
| `app.old` | Not mounted (previous version, for `rollback`) | Until the next `update` or `remove` |
| `policy` | Not mounted (saved settings, out of the app's reach) | Until `config reset`; `remove` deletes only `net` |
| `icon.png` | Not mounted (icon of the menu entry) | Until `desktop remove` or `remove` |
| `config` | `~/.config` | Persistent |
| `data` | `~/.local/share` | Persistent |
| `state` | `~/.local/state` | Persistent |
| `cache` | `~/.cache` | Persistent, see `--clear-cache` |
| `tmp` | `/tmp` | Wiped at start and exit |
| `runtime` | Not mounted (reserved) | Wiped at start and exit |

The sandbox home is `/home/sandbox`. Files written there outside the directories above are lost on exit.

Only one instance of a sandboxed app can run at a time; `run` refuses to start a second one.

## Sandbox policy

None of this applies to [unsandboxed apps](#unsandboxed-apps).

| Resource | Access |
|---|---|
| Host home directory | None |
| `/usr`, system libraries, selected `/etc` files | Read-only |
| Network | None, unless `--net` or a saved `net yes` |
| Wayland, PipeWire, PulseAudio | Individual sockets, on by default |
| GPU | `/dev/dri`, on by default |
| D-Bus, X11 | None |
| Environment variables | Cleared, then set to a small fixed list |

## Security notes

- **One malicious unsandboxed app defeats the sandbox of all others**: it can change their files and saved settings, and this script.
- **Without `unsquashfs`, `add` without `--unsandboxed` executes the AppImage unsandboxed** to extract it, and prints a warning. The same happens for files that are not 64-bit ELF. Install `squashfs-tools` before adding anything you do not trust.
- PipeWire and PulseAudio access may let an app record from your microphone, not only play sound. Use `--no-audio` if it is not needed.
- GPU access also exposes `/sys/devices` read-only, which reveals hardware details. Use `--no-gpu` if it is not needed.
- Menu entries are generated, not copied from the AppImage. Its name, window class and icon are used, and all three can be faked: "(AppImage)" or "(AppImage, unsandboxed)" after the name tells an entry from a native app. Your desktop decodes the icon outside the sandbox; only PNG files up to 1 MiB and 1024x1024 are used, otherwise a generic icon.
- With network access the app shares the host network, including services on localhost and your LAN.
- There is no seccomp filter and there are no resource limits. The host kernel is shared. For highly suspicious software, use a disposable VM.

## Limitations

The first, second and last apply only to sandboxed apps.

- No X11, so X11-only apps will not start.
- No D-Bus, so portals, notifications and file choosers that depend on it will not work.
- Menu entries are tested only as files, not in a real Plasma session. Taskbar grouping depends on the window class the AppImage declares.
- No way to share host files with an app. Copy them into its `data` directory instead.
