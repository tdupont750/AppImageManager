# Sandbox

## Saved settings

`config set <app-id> <key> <yes|no>` saves `net`, `wayland`, `x11`, `audio` or `gpu` for one app. A `run` option overrides the saved setting for that run, and a saved setting overrides the default. `status <app-id>` shows the result and where each value comes from.

- **`net yes` gives the app network access on every run.** `run` prints a line when that happens.
- **`x11 yes` gives the app the X11 socket on every run**, see the X11 note below. `run` prints a line when that happens.
- `update` and `rollback` keep saved settings, so a new version gets them too. `update` lists them before asking.
- `remove app-only` forgets a saved `net` or `x11`, so nothing added under that id later inherits network or X11 access. It keeps the others.
- If a saved setting is damaged, `run` refuses to start until you `config reset` it.

## Sandbox policy

None of this applies to [unsandboxed apps](unsandboxed.md).

| Resource | Access |
|---|---|
| Host home directory | None |
| The app's own `data` directory | Read-write, as `~/.local/share` and at its host path |
| `/usr`, system libraries, selected `/etc` files | Read-only |
| Network | None, unless `--net` or a saved `net yes` |
| Wayland, PipeWire, PulseAudio | Individual sockets, on by default |
| GPU | `/dev/dri`, on by default |
| X11 | One local display socket plus its cookie, only with `--x11` or a saved `x11 yes` |
| D-Bus | None |
| Environment variables | Cleared, then set to a small fixed list |

## Security notes

- **One malicious unsandboxed app defeats the sandbox of all others**: it can change their files and saved settings, and this script.
- An AppImage is never executed outside the sandbox, except by `run` for an unsandboxed app. `add` and `update` unpack it with `unsquashfs`, and refuse to work without it.
- **X11 has no isolation between clients.** An app with `--x11` can read the contents of other windows, log keystrokes and send input to other apps, which is close to an escape from the sandbox. Prefer Wayland, and use `--x11` only for apps that need it. Only the socket of your own `DISPLAY` is bound (not `/tmp/.X11-unix`), plus a cookie for that display, not your `~/.Xauthority`. TCP displays (`host:0`) are not supported, and the cookie needs `xauth`.
- The app's `data` directory is also mounted at its host path, so that files dragged from it open. This shows the app that path, which usually contains your username. The app can change or delete anything in `data`, so put only copies there.
- **Treat `data` as untrusted when you browse it**, with `explore` or otherwise. Your file manager runs outside the sandbox: it may parse the app's files for previews, a link the app created there can lead to your own files, and a program, script or `.desktop` file started from there runs with full access to your account.
- PipeWire and PulseAudio access may let an app record from your microphone, not only play sound. Use `--no-audio` if it is not needed.
- GPU access also exposes `/sys/devices` read-only, which reveals hardware details. Use `--no-gpu` if it is not needed.
- Menu entries are generated, not copied from the AppImage. Its name, window class and icon are used, and all three can be faked: "(AppImage)" or "(AppImage, unsandboxed)" after the name tells an entry from a native app. Your desktop decodes the icon outside the sandbox; only PNG files up to 1 MiB and 1024x1024 are used, otherwise a generic icon.
- With network access the app shares the host network, including services on localhost and your LAN.
- There is no seccomp filter and there are no resource limits. The host kernel is shared. For highly suspicious software, use a disposable VM.

## Limitations

The first, second and last apply only to sandboxed apps.

- X11 is off by default, so X11-only apps will not start without `--x11`. Not tested against a real X server.
- No D-Bus, so portals, notifications and file choosers that depend on it will not work.
- Menu entries are tested only as files, not in a real Plasma session. Taskbar grouping depends on the window class the AppImage declares.
- No way to share other host files with an app. Copy them into its `data` directory (`~/.var/img/<app-id>/data`, opened by `explore`) instead. Dragging a file onto the app works only from there, since a drop passes only the file's host path. Not tested with a real desktop.
