# Unsandboxed apps

`add unsandboxed <file> [<app-id>]` stores the original AppImage and `run` starts it directly, as if you had started the file yourself. **It gets full access to your account: files, network, D-Bus, X11, everything.** Use it only for apps you trust that do not work in the sandbox.

- `add` and `update` pick an app-id as usual if you give none. A file can claim the id of any unsandboxed app to get its full access, so check the app and file that `update` shows before you agree. `update --yes` does not ask, and therefore requires the id.
- `update`, `rollback`, `desktop` and `remove` work as usual. `update` never changes the mode; to switch, `remove` the app and `add` it again. `status` shows the mode.
- Sandbox options, `--clear-cache`, `config set` and `explore` are errors. Several instances can run at once.
- The app keeps its data in your real home directory. `remove` does not delete that, not even `remove purge`.
- Most AppImages need FUSE to start, older ones the library `libfuse.so.2`. If it is missing, try `APPIMAGE_EXTRACT_AND_RUN=1 ./aim.sh run <app-id>`, which starts more slowly.
- If an app updates itself, aim does not ask, and `rollback` returns to the version before the last `aim.sh update`.
- `add`, `update`, `desktop add` and `desktop refresh` never execute the image. If they cannot read its metadata, the app-id comes from the file name, and the menu entry gets a generic name and icon.
- Without `unsquashfs`, `rollback` still works, but warns and leaves the menu entry as it was.
