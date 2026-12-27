# aim: AppImageMan

`aim.sh` runs untrusted AppImages in a [bubblewrap](https://github.com/containers/bubblewrap) sandbox. Each app gets its own persistent storage, no access to your home directory, and no network unless you allow it.

> **Status: early.** Tested only with a synthetic AppImage in a container, not with real apps, Wayland, audio or GPU. Do not rely on it for isolation until you have verified it on your system.

## Requirements

- Linux, bash, coreutils
- `bwrap` (package `bubblewrap`)
- `unsquashfs` (package `squashfs-tools`): optional, but see the warning under [Security notes](#security-notes)

## Usage

```bash
./aim.sh add ~/Downloads/Editor.AppImage                       # app id from metadata
./aim.sh add ~/Downloads/Editor.AppImage org.example.Editor    # explicit app id
./aim.sh run org.example.Editor
./aim.sh run org.example.Editor --net -- file.txt   # args after -- go to the app
./aim.sh list
./aim.sh remove org.example.Editor                  # keeps app data
./aim.sh remove org.example.Editor --purge-data     # deletes everything, asks first
```

App ids are reverse-DNS style; letters, digits, `.`, `_` and `-` are allowed. If you omit the id, `add` prints the one it picks, using the first of these that works:

1. The AppStream `<id>` in the image's metainfo
2. The name of its `.desktop` file, as `local.<name>` if it is not reverse-DNS
3. The AppImage file name without version and architecture, as `local.<name>`

The AppImage controls this metadata, so it could claim another app's id. For that reason `add` refuses a derived id that already has data; pass the id explicitly to reuse the data.

`run` options:

| Option | Effect |
|---|---|
| `--net` | Allow network access (off by default) |
| `--no-wayland` | Do not expose the Wayland socket |
| `--no-audio` | Do not expose the PipeWire and PulseAudio sockets |
| `--no-gpu` | Do not expose `/dev/dri` and related `/sys` paths |
| `--clear-cache` | Empty the app's cache before starting |
| `--dry-run` | Print the `bwrap` command instead of running it |

To update an app, `remove` it (without `--purge-data`) and `add` the new file with the same id given explicitly.

## Storage

Everything for an app lives in `~/.var/img/<app-id>/`. Set `AIM_ROOT` to use a different base directory. Flatpak's `~/.var/app/` is never touched.

| Directory | In the sandbox | Lifetime |
|---|---|---|
| `app` | `/app` (read-only) | Until `remove` |
| `config` | `~/.config` | Persistent |
| `data` | `~/.local/share` | Persistent |
| `state` | `~/.local/state` | Persistent |
| `cache` | `~/.cache` | Persistent, see `--clear-cache` |
| `tmp` | `/tmp` | Wiped at start and exit |
| `runtime` | Not mounted (reserved) | Wiped at start and exit |

The sandbox home is `/home/sandbox`. Files written there outside the directories above are lost on exit.

Run only one instance of an app at a time: starting or exiting one wipes the `tmp` directory of the other.

## Sandbox policy

| Resource | Access |
|---|---|
| Host home directory | None |
| `/usr`, system libraries, selected `/etc` files | Read-only |
| Network | None, unless `--net` |
| Wayland, PipeWire, PulseAudio | Individual sockets, on by default |
| GPU | `/dev/dri`, on by default |
| D-Bus, X11 | None |
| Environment variables | Cleared, then set to a small fixed list |

## Security notes

- **Without `unsquashfs`, `add` executes the AppImage unsandboxed** to extract it, and prints a warning. The same happens for files that are not 64-bit ELF. Install `squashfs-tools` before adding anything you do not trust.
- PipeWire and PulseAudio access may let an app record from your microphone, not only play sound. Use `--no-audio` if it is not needed.
- GPU access also exposes `/sys/devices` read-only, which reveals hardware details. Use `--no-gpu` if it is not needed.
- With `--net` the app shares the host network, including services on localhost and your LAN.
- There is no seccomp filter and there are no resource limits. The host kernel is shared. For highly suspicious software, use a disposable VM.

## Limitations

- No X11, so X11-only apps will not start.
- No D-Bus, so portals, notifications and file choosers that depend on it will not work.
- No way to share host files with an app. Copy them into its `data` directory instead.
