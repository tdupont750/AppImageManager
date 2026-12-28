# Storage and updates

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
| `policy` | Not mounted (saved settings, out of the app's reach) | Until `config reset`; `remove app-only` deletes only `net` |
| `icon.png` | Not mounted (icon of the menu entry) | Until `desktop remove` or `remove` |
| `config` | `~/.config` | Persistent |
| `data` | `~/.local/share`, and its host path (for [drag and drop](sandbox.md#limitations)) | Persistent |
| `state` | `~/.local/state` | Persistent |
| `cache` | `~/.cache` | Persistent, see `--clear-cache` |
| `tmp` | `/tmp` | Wiped at start and exit |
| `runtime` | Not mounted (reserved) | Wiped at start and exit |

The sandbox home is `/home/sandbox`. Files written there outside the directories above are lost on exit.

Only one instance of a sandboxed app can run at a time; `run` refuses to start a second one.
