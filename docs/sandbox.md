# Sandbox

## Saved settings

`config set <app-id> <key> <yes|no>` saves `net`, `wayland`, `audio` or `gpu` for one app. A `run` option overrides the saved setting for that run, and a saved setting overrides the default. `status <app-id>` shows the result and where each value comes from.

- **`net yes` gives the app network access on every run.** `run` prints a line when that happens.
- `update` and `rollback` keep saved settings, so a new version gets them too. `update` lists them before asking.
- `remove app-only` forgets a saved `net`, so nothing added under that id later inherits network access. It keeps the others.
- If a saved setting is damaged, `run` refuses to start until you `config reset` it.

## Sandbox policy

None of this applies to [unsandboxed apps](unsandboxed.md).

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
- An AppImage is never executed outside the sandbox, except by `run` for an unsandboxed app. `add` and `update` unpack it with `unsquashfs`, and refuse to work without it.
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
