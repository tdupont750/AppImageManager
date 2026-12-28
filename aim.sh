#!/usr/bin/env bash
# aim.sh - AppImage Manager: run untrusted AppImages in a bubblewrap sandbox.
# See README.md and docs/ for usage and the sandbox policy.
#
# Storage: ~/.var/img/<id>/{app,app.old,policy,icon.png,config,data,cache,state,runtime,tmp}
# (~/.var/app is reserved for Flatpak.)
# "app" is a directory (extracted image, sandboxed) or a regular file (original
# image from add unsandboxed, runs directly on the host).
#
# Future work: separate unprivileged Linux account, seccomp, landlock,
# resource limits, D-Bus (deliberately not supported).

set -euo pipefail

AIM_ROOT="${AIM_ROOT:-$HOME/.var/img}"
SANDBOX_HOME=/home/sandbox

# ── Globals ──────────────────────────────────────────────────────────────────

# Set by parse_args and read by the cmd_* functions. Nothing else assigns them,
# except that resolve_target sets OPT_ID.
COMMAND=""
OPT_HELP_TOPIC=""    # help; a command, empty = the overview
OPT_ID=""            # app-id, already checked; empty = derive it from OPT_FILE.
                     # resolve_target does that for all but add and update
OPT_FILE=""          # AppImage to add or update from, or to derive the app-id from
FILE_VERSION=""      # version read from the file given to run, if any
OPT_FILE_DEFAULT=0   # OPT_FILE was not given but found in the working directory
OPT_MODE=""           # add: bwrap or unsandboxed
OPT_NO_DESKTOP=0     # add
OPT_YES=0            # update, --add-alias, --remove-alias
OPT_REMOVE=""        # remove: app-only, data-only or purge
OPT_STATUS_KEY=""    # status; empty = all of them
OPT_ALL=0            # status: the full table, even if there is a default app; desktop refresh: all apps
OPT_CONFIG_VERB=""   # config: set or reset
OPT_CONFIG_KEY=""    # config; empty = every key (reset only)
OPT_CONFIG_VALUE=""  # config set
OPT_DESKTOP_VERB=""  # desktop: add, refresh, remove or explore
declare -A OPT_POLICY=()  # run; only the keys given as flags
OPT_CLEAR_CACHE=0    # run
OPT_DRY_RUN=0        # run
OPT_GUI_ERRORS=0     # run
APP_ARGS=()          # run; everything after --

# Sandbox settings, each yes or no.
POLICY_KEYS=(net wayland x11 audio gpu)
declare -rA POLICY_DEFAULT=([net]=no [wayland]=yes [x11]=no [audio]=yes [gpu]=yes)
declare -A POLICY=()         # effective values, set by resolve_policy
declare -A POLICY_SOURCE=()  # flag, saved or default; set by resolve_policy

IMAGES=()            # AppImages in the working directory, set by find_images
SANDBOX_ARGS=()      # bwrap arguments, set by build_sandbox_args

# ── Messages ─────────────────────────────────────────────────────────────────

die() {
  echo "aim: $*" >&2
  ((!OPT_GUI_ERRORS)) || gui_error "$*"
  exit 1
}
# Nobody sees stderr when an app is started from the menu.
gui_error() {
  kdialog --title aim --error "$1" >/dev/null 2>&1 \
    || notify-send -- aim "$1" >/dev/null 2>&1 || true
}
warn() { echo "aim: warning: $*" >&2; }
usage_error() {
  local topic=""
  ! is_command "$COMMAND" || topic="$COMMAND "
  echo "aim: $* (see: aim.sh $topic--help)" >&2
  exit 2
}

usage() {
  cat <<'EOF'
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

<file> is an AppImage. <app-id> selects an installed app. Without one, commands
use the AppImage in the working directory if there is exactly one. In its place
you can also give:
  - an AppImage file: it only selects the installed app with its id
  - a part of an id, ignoring case: first the whole id, then its start, then
    any part. It must match exactly one app.

examples:
  aim.sh add bwrap Editor.AppImage
  aim.sh run org.example.Editor --net
  aim.sh run editor

Options and details: aim.sh <command> --help
EOF
}

# Print how <app-id> selects an app, then the lines given as arguments.
app_selection_help() {
  cat <<'EOF'

<app-id> selects an installed app. In its place you can also give:
  - an AppImage file: it only selects the installed app with its id
  - a part of an id, ignoring case: first the whole id, then its start, then
    any part. It must match exactly one app.
EOF
  printf '%s\n' "$@"
}

# Print the help of command $1. Every option parse_args accepts belongs here.
command_usage() {
  case "$1" in
    run) cat <<'EOF'
usage: aim.sh run [<app-id>] [options] [-- <args>...]

Run an installed app, in the sandbox unless it was added with `add unsandboxed`.
Everything after -- goes to the app.

  --net, --no-net          Network access, including services on localhost and
                           your LAN (default: no)
  --wayland, --no-wayland  Wayland socket (default: yes)
  --x11, --no-x11          X11 socket. X11 has no isolation between clients: the
                           app can read other windows and keystrokes and send
                           input to them (default: no)
  --audio, --no-audio      Audio sockets, may include the microphone
                           (default: yes)
  --gpu, --no-gpu          GPU devices (default: yes)
  --clear-cache            Empty the app's cache first
  --dry-run                Print the command that would run, change nothing
  --gui-errors             Also show aim's own errors in a dialog

- These options override saved settings, see: aim.sh config --help
- A sandboxed app can open files dragged onto it only from its data directory.
  Copy them there first, see: aim.sh explore --help
- An unsandboxed app takes only --dry-run and --gui-errors.
EOF
    app_selection_help 'Without one, the only AppImage in the working directory is used.' \
      'It never asks. A file selects only the app: the installed version runs,' \
      'not the file. If both versions are known and differ, a warning says so' \
      '(sandboxed apps).'
      ;;
    add) cat <<'EOF'
usage: aim.sh add <mode> [<file> [<app-id>]] [--no-desktop]

Install an AppImage and add it to the application menu. The mode is required
and cannot be changed later.

  bwrap        Extract it and run it in a bubblewrap sandbox.
  unsandboxed  Store the file as is and run it without a sandbox, with FULL
               ACCESS to your account, files and network. Asks first if you
               do not name the file.

  --no-desktop  Do not add a menu entry, see: aim.sh desktop --help

- If the menu entry cannot be written, the app is still added, with a warning.
- Without a file, the only AppImage in the working directory is used.
- Without an app-id, it is taken from the AppImage's metadata or file name, and
  refused if that id already has data. Pass the id to use that data.
- App-ids are reverse-DNS style, e.g. com.example.App, and must not end in
  .AppImage or be a key of status, e.g. net.
EOF
      ;;
    update) cat <<'EOF'
usage: aim.sh update [<file> [<app-id>]] [-y]

Replace an installed app's version. Its data and saved settings are kept, and
so is the previous version, see: aim.sh rollback --help

  -y, --yes  Do not ask for confirmation. Needs the file, and for an
             unsandboxed app also the app-id.

- Without a file, the only AppImage in the working directory is used.
- Without an app-id, it is taken from the AppImage's metadata or file name. If
  you added the app under an id of your own, pass that.
- An app-id may be part of one, ignoring case, if that matches one installed
  app. It is shown, and --yes then does not apply: pass the exact id.
EOF
      ;;
    rollback) cat <<'EOF'
usage: aim.sh rollback [<app-id>]

Swap an app's current and previous version. Run it again to undo.

- Config and data are not rolled back. The older version may not be able to
  read what the newer one saved.
EOF
    app_selection_help 'Without one, the only AppImage in the working directory is used.' \
      'It asks first unless the id was given in full.'
      ;;
    remove) cat <<'EOF'
usage: aim.sh remove <mode> [<app-id>]

Delete an app, its data, or both. The mode is required.

  app-only   Delete the binaries, the previous version and the menu entry. Data
             and saved settings are kept, except for a saved "net", so that
             nothing added later inherits network access.
  data-only  Delete its data and all saved settings, keep the app. Refused
             while the app runs. You type the app-id to confirm.
  purge      Both of the above. You type the app-id to confirm.

- Files an unsandboxed app created elsewhere are never deleted.
EOF
    app_selection_help 'Without one, the only AppImage in the working directory is used.' \
      'app-only asks first unless the id was given in full. data-only and purge' \
      'need the full id.'
      ;;
    list) cat <<'EOF'
usage: aim.sh list

Print the app-ids of all installed apps.
EOF
      ;;
    status) cat <<'EOF'
usage: aim.sh status [<app-id>] [<key>]
       aim.sh status --all

Show one app and its sandbox settings, or the setup and all apps. Without
arguments, it shows the app of the only AppImage in the working directory, or
everything if there is none or more than one.

  --all  Always show the setup and all apps

With a key, print only its value, for use in scripts:
  dir                       The app's storage directory
  installed                 yes or no
  sandbox                   yes, or no for an unsandboxed app
  rollback                  yes if there is a previous version
  desktop                   yes if it is in the application menu
  net, wayland, x11, audio, gpu
                            What run uses without options, yes or no. Not for
                            unsandboxed apps.
EOF
    app_selection_help 'It never asks. With a key, <app-id> must be exact, so that scripts get what' \
      'they ask for.'
      ;;
    explore) cat <<'EOF'
usage: aim.sh explore [<app-id>]

Open an app's data directory in your default file manager. Files can be dragged
onto a sandboxed app only from there.

- The directory is the app's ~/.local/share. Its settings and cache are not in
  it.
- The app controls what is in it: do not start programs or scripts from there,
  and beware of links, which can point to your own files.
- Not for unsandboxed apps, which do not use it.
- Needs xdg-open.
EOF
    app_selection_help 'Without one, the only AppImage in the working directory is used.' \
      'It never asks. An app removed with app-only needs the full id or a file.'
      ;;
    config) cat <<'EOF'
usage: aim.sh config set [<app-id>] <key> <yes|no>
       aim.sh config reset [<app-id>] [<key>]

Save a sandbox setting for all later runs of an app, or go back to the default.
Without a key, reset forgets all saved settings.

keys:
  net      Network access (default: no). With "yes", EVERY run has it.
  wayland  Wayland socket (default: yes)
  x11      X11 socket (default: no). With "yes", EVERY run lets the app read
           other windows and keystrokes and send input to them.
  audio    Audio sockets, may include the microphone (default: yes)
  gpu      GPU devices (default: yes)

- The options of run override saved settings.
- Settings cannot be set for an unsandboxed app.
EOF
    app_selection_help 'Without one, the only AppImage in the working directory is used.' \
      'It asks first unless the id was given in full.'
      ;;
    desktop) cat <<'EOF'
usage: aim.sh desktop add [<app-id>]
       aim.sh desktop refresh [<app-id> | --all]
       aim.sh desktop remove [<app-id>]
       aim.sh desktop explore

Manage the application menu entries of installed apps.

  add      Add an app to the menu, or rewrite its entry
  refresh  Rewrite an entry that exists, never add one
  remove   Remove an app from the menu
  explore  Open the directory of the entries in your default file manager

  --all  Refresh the entries of all apps. Apps without one are skipped.

- The menu entry runs the app with its saved settings, see:
  aim.sh config --help
- If you move this script, run refresh --all: the entries contain its path.
- add and refresh overwrite changes you made to an entry, and so do update and
  rollback.
- explore takes no app-id: all apps share the directory, also those not
  installed by aim. The entries of aim are named aim-<app-id>.desktop. It needs
  xdg-open.
EOF
    app_selection_help 'Without one, the only AppImage in the working directory is used.' \
      'It never asks.'
      ;;
    --add-alias|--remove-alias) cat <<'EOF'
usage: aim.sh --add-alias [-y]
       aim.sh --remove-alias [-y]

Add the shell alias "aim" for this script to ~/.bashrc and ~/.zshrc, or remove
it. Files that do not exist are skipped.

  -y, --yes  Do not ask for each file

If you move this script, remove the alias and add it again.
EOF
      ;;
    *) die "no help for: $1 (internal bug)" ;;
  esac
}

# ── Argument parsing ─────────────────────────────────────────────────────────

check_id() {
  [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "invalid app-id: '${1:-}'"
  [[ "$1" != *..* ]] || die "invalid app-id: '$1'"
}

is_command() {
  case "$1" in
    add|update|rollback|run|config|desktop|list|status|explore|remove) ;;
    --add-alias|--remove-alias) ;;
    *) return 1 ;;
  esac
}

is_policy_key() {
  case "$1" in
    net|wayland|x11|audio|gpu) ;;
    *) return 1 ;;
  esac
}

is_status_key() {
  case "$1" in
    dir|installed|sandbox|rollback|desktop) ;;
    *) is_policy_key "$1" ;;
  esac
}

check_policy_key() {
  is_policy_key "$1" || usage_error "unknown setting: '$1'; use net, wayland, x11, audio or gpu"
}

# True if $1 names an AppImage file, not an app-id. Must not look at the disk:
# files in the working directory would change the meaning of an app-id.
is_file_arg() {
  [[ "$1" == */* || "$1" == *.[Aa][Pp][Pp][Ii][Mm][Aa][Gg][Ee] ]]
}

# Take $1 as the app to work on: an app-id, or a file for resolve_target.
set_target() {
  if is_file_arg "$1"; then
    OPT_FILE=$1
  else
    check_id "$1"
    OPT_ID=$1
  fi
}

# Set IMAGES to the AppImages in the working directory.
find_images() {
  local f
  IMAGES=()
  # With "./", a name starting with "-" is not taken for an option.
  for f in ./*.[Aa][Pp][Pp][Ii][Mm][Aa][Gg][Ee]; do
    [[ ! -f "$f" ]] || IMAGES+=("$f")
  done
}

# Use the only AppImage in the working directory. $1 is what the command needs.
# If the command deletes, downgrades or grants something, resolve_target must
# ask first. Call this only if the argument is missing, not if it is empty.
default_image() {
  find_images
  ((${#IMAGES[@]} > 0)) \
    || usage_error "$COMMAND needs $1; there is no AppImage in the working directory"
  if ((${#IMAGES[@]} > 1)); then
    echo "aim: AppImages in the working directory:" >&2
    printf '  %q\n' "${IMAGES[@]}" >&2
    usage_error "$COMMAND needs $1; there is more than one AppImage to choose from"
  fi
  OPT_FILE=${IMAGES[0]}
  OPT_FILE_DEFAULT=1
}

# Parse and validate the whole command line before any command runs, so that a
# typo can never take effect halfway.
parse_args() {
  COMMAND=${1:-help}
  shift || true
  case "$COMMAND" in
    -h|--help|help)
      COMMAND=help
      (($# <= 1)) || usage_error "unexpected argument for help: $2"
      case "${1:-}" in
        ""|-h|--help) ;;
        *) is_command "$1" || usage_error "unknown command: $1"
           OPT_HELP_TOPIC=$1 ;;
      esac
      return 0
      ;;
  esac
  is_command "$COMMAND" || usage_error "unknown command: $COMMAND"

  local -a pos=()
  while (($#)); do
    case "$1" in
      -h|--help) OPT_HELP_TOPIC=$COMMAND COMMAND=help; return 0 ;;
      -*) ;;
      *) pos+=("$1"); shift; continue ;;
    esac
    case "$COMMAND $1" in
      "add --no-desktop") OPT_NO_DESKTOP=1 ;;
      "update -y"|"update --yes") OPT_YES=1 ;;
      "--add-alias -y"|"--add-alias --yes") OPT_YES=1 ;;
      "--remove-alias -y"|"--remove-alias --yes") OPT_YES=1 ;;
      "status --all"|"desktop --all") OPT_ALL=1 ;;
      "run --net"|"run --wayland"|"run --x11"|"run --audio"|"run --gpu")
        OPT_POLICY[${1#--}]=yes ;;
      "run --no-net"|"run --no-wayland"|"run --no-x11"|"run --no-audio"|"run --no-gpu")
        OPT_POLICY[${1#--no-}]=no ;;
      "run --clear-cache") OPT_CLEAR_CACHE=1 ;;
      "run --dry-run") OPT_DRY_RUN=1 ;;
      "run --gui-errors") OPT_GUI_ERRORS=1 ;;
      "run --") shift; APP_ARGS=("$@"); break ;;
      *) usage_error "unknown option for $COMMAND: $1" ;;
    esac
    shift
  done

  if [[ "$COMMAND" == add ]]; then
    ((${#pos[@]})) || usage_error "add needs a mode: bwrap or unsandboxed"
    case "${pos[0]}" in
      bwrap|unsandboxed) OPT_MODE=${pos[0]} ;;
      *) ! is_file_arg "${pos[0]}" || usage_error "add needs a mode before the file, e.g.: add bwrap ${pos[0]@Q}"
         usage_error "unknown mode: ${pos[0]}; use bwrap or unsandboxed" ;;
    esac
    pos=("${pos[@]:1}")
  fi

  if [[ "$COMMAND" == remove ]]; then
    ((${#pos[@]})) || usage_error "remove needs a mode: app-only, data-only or purge"
    case "${pos[0]}" in
      app-only|data-only|purge) OPT_REMOVE=${pos[0]} ;;
      *) usage_error "unknown mode: ${pos[0]}; use app-only, data-only or purge" ;;
    esac
    pos=("${pos[@]:1}")
  fi

  local n=${#pos[@]}
  case "$COMMAND" in
    add|update)
      ((n <= 2)) || usage_error "unexpected argument for $COMMAND: ${pos[2]}"
      if ((n == 0)); then
        # Nobody would get to check which file it is.
        ((!OPT_YES)) || usage_error "update --yes needs an AppImage file"
        default_image "an AppImage file"
      else
        OPT_FILE=${pos[0]}
      fi
      # An empty id is an error, not a request to derive one.
      if ((n == 2)); then
        check_id "${pos[1]}"
        [[ "$COMMAND" != add ]] || ! is_file_arg "${pos[1]}" \
          || usage_error "an app-id must not end in .AppImage: ${pos[1]}"
        # "status net" and "config reset net" mean the key.
        [[ "$COMMAND" != add ]] || ! is_status_key "${pos[1]}" \
          || usage_error "an app-id must not be the name of a status key: ${pos[1]}"
        OPT_ID=${pos[1]}
      fi
      ;;
    rollback|run|explore|remove)
      if ((n > 1)); then
        [[ "$COMMAND" != run ]] || usage_error "unexpected argument: ${pos[1]}; app arguments go after --"
        usage_error "unexpected argument for $COMMAND: ${pos[1]}"
      fi
      if ((n == 1)); then
        set_target "${pos[0]}"
      else
        default_image "an app-id or AppImage file"
      fi
      ;;
    config)
      OPT_CONFIG_VERB=${pos[0]:-}
      # Where the key is: after the app, or in its place if there is none.
      local max k=2
      ((n < 2)) || ! is_policy_key "${pos[1]}" || k=1
      case "$OPT_CONFIG_VERB" in
        set)
          max=4
          ((n != 4)) || k=2
          ((n >= k + 2)) || usage_error "config set needs a setting and yes or no, after the app-id or file if you give one"
          ;;
        reset)
          max=3
          ((n != 3)) || k=2
          ((n >= 2)) || k=1
          ;;
        *) usage_error "config needs set or reset, got: '$OPT_CONFIG_VERB'" ;;
      esac
      ((n <= max)) || usage_error "unexpected argument for config $OPT_CONFIG_VERB: ${pos[max]}"
      if ((n > k)); then
        check_policy_key "${pos[k]}"
        OPT_CONFIG_KEY=${pos[k]}
      fi
      if [[ "$OPT_CONFIG_VERB" == set ]]; then
        OPT_CONFIG_VALUE=${pos[k + 1]}
        [[ "$OPT_CONFIG_VALUE" == yes || "$OPT_CONFIG_VALUE" == no ]] \
          || usage_error "invalid value: '$OPT_CONFIG_VALUE'; use yes or no"
      fi
      if ((k == 2)); then
        set_target "${pos[1]}"
      else
        default_image "an app-id or AppImage file"
      fi
      ;;
    desktop)
      OPT_DESKTOP_VERB=${pos[0]:-}
      ((!OPT_ALL)) || [[ "$OPT_DESKTOP_VERB" == refresh ]] \
        || usage_error "--all works only with desktop refresh"
      case "$OPT_DESKTOP_VERB" in
        add|remove) ;;
        refresh)
          if ((OPT_ALL)); then
            ((n == 1)) || usage_error "desktop refresh --all takes no app: ${pos[1]}"
            return 0
          fi
          ;;
        explore)
          ((n == 1)) || usage_error "desktop explore takes no app: ${pos[1]}"
          return 0
          ;;
        *) usage_error "desktop needs add, refresh, remove or explore, got: '$OPT_DESKTOP_VERB'" ;;
      esac
      ((n <= 2)) || usage_error "unexpected argument for desktop $OPT_DESKTOP_VERB: ${pos[2]}"
      if ((n == 2)); then
        set_target "${pos[1]}"
      else
        default_image "an app-id or AppImage file"
      fi
      ;;
    status)
      ((n <= 2)) || usage_error "unexpected argument for status: ${pos[2]}"
      if ((OPT_ALL)); then
        ((n == 0)) || usage_error "status --all takes no app or key: ${pos[0]}"
      elif ((n == 0)); then
        find_images
        ((${#IMAGES[@]} != 1)) || default_image "an app-id or AppImage file"
      elif ((n == 1)) && is_status_key "${pos[0]}"; then
        OPT_STATUS_KEY=${pos[0]}
        default_image "an app-id or AppImage file"
      else
        set_target "${pos[0]}"
        if ((n == 2)); then
          is_status_key "${pos[1]}" \
            || usage_error "unknown status key: ${pos[1]}; use dir, installed, sandbox, rollback, desktop, net, wayland, x11, audio or gpu"
          OPT_STATUS_KEY=${pos[1]}
        fi
      fi
      ;;
    list|--add-alias|--remove-alias)
      ((n == 0)) || usage_error "unexpected argument for $COMMAND: ${pos[0]}"
      ;;
  esac
}

# ── AppImage format ──────────────────────────────────────────────────────────

# Read an unsigned little-endian integer of $2 bytes at offset $1 of file $3.
le_uint() {
  local off=$1 len=$2 f=$3 bytes b v=0 i
  bytes=$(od -An -v -tu1 -j "$off" -N "$len" "$f")
  # shellcheck disable=SC2086
  set -- $bytes
  for ((i = $# ; i > 0; i--)); do
    b=${!i}
    v=$((v * 256 + b))
  done
  echo "$v"
}

# SquashFS offset of a type-2 AppImage = end of the ELF (little-endian only).
appimage_offset() {
  local f=$1 magic class data
  magic=$(od -An -c -N4 "$f" | tr -d ' ')
  [[ "$magic" == '177ELF' ]] || return 1
  class=$(od -An -tu1 -j4 -N1 "$f" | tr -d ' ')
  data=$(od -An -tu1 -j5 -N1 "$f" | tr -d ' ')
  [[ "$data" == 1 ]] || return 1
  local shoff shentsize shnum
  case "$class" in
    1) # ELF32
      shoff=$(le_uint 32 4 "$f")
      shentsize=$(le_uint 46 2 "$f")
      shnum=$(le_uint 48 2 "$f")
      ;;
    2) # ELF64
      shoff=$(le_uint 40 8 "$f")
      shentsize=$(le_uint 58 2 "$f")
      shnum=$(le_uint 60 2 "$f")
      ;;
    *) return 1 ;;
  esac
  echo $((shoff + shentsize * shnum))
}

is_elf() { [[ "$(od -An -v -tx1 -N4 -- "$1" | tr -d ' \n')" == 7f454c46 ]]; }

# ── App mode ─────────────────────────────────────────────────────────────────

# True if $1 (an app or app.old path) is a stored original image. Extraction
# always produces a directory, so an image cannot choose to be unsandboxed.
is_image() { [[ -f "$1" && ! -L "$1" ]]; }

# Print sandboxed, unsandboxed, broken or none for the app path $1.
app_mode() {
  if [[ -L "$1" ]]; then echo broken
  elif [[ -d "$1" && -x "$1/AppRun" ]]; then echo sandboxed
  elif [[ -f "$1" && -x "$1" ]]; then echo unsandboxed
  elif [[ -e "$1" ]]; then echo broken
  else echo none
  fi
}

# ── App ids ──────────────────────────────────────────────────────────────────

is_rdns() {
  [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_-]*(\.[A-Za-z_][A-Za-z0-9_-]*){2,}$ ]]
}

# Turn an arbitrary name into local.<name>; fails if nothing usable is left.
local_id() {
  local n
  n=$(printf '%s' "$1" | LC_ALL=C tr -cs 'A-Za-z0-9_.-' '-' | tr -s '.')
  while [[ "$n" == [-_.]* ]]; do n=${n#?}; done
  while [[ "$n" == *[-_.] ]]; do n=${n%?}; done
  [[ -n "$n" ]] && echo "local.$n"
}

# Print "<id> <source>" for the extracted image $1 of AppImage file $2.
# The image is untrusted: the caller must still validate the id and must not
# let it select an existing app's data without the user confirming.
derive_id() {
  local root=$1 file=$2 f id text
  local re='<id( [^>]*)?>[[:space:]]*([^<[:space:]]+)[[:space:]]*</id>'

  # Metainfo, only if all files agree on one id (add-ons may ship their own).
  local found=""
  for f in "$root"/usr/share/metainfo/*.xml "$root"/usr/share/appdata/*.xml; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    text=$(head -c 1048576 -- "$f" | tr -d '\0')
    [[ "$text" =~ $re ]] || continue
    id=${BASH_REMATCH[2]%.desktop}
    is_rdns "$id" || continue
    [[ -z "$found" || "$found" == "$id" ]] || { found=""; break; }
    found=$id
  done
  [[ -z "$found" ]] || { echo "$found metainfo"; return 0; }

  # Desktop file name. Usually a symlink; only the name is used.
  for f in "$root"/*.desktop; do
    [[ -e "$f" || -L "$f" ]] || continue
    id=$(basename -- "$f" .desktop)
    is_rdns "$id" || id=$(local_id "$id") || continue
    echo "$id desktop-file"
    return 0
  done

  # AppImage file name without extension, version and architecture.
  id=$(basename -- "$file")
  id=${id%.[Aa]pp[Ii]mage}
  id=$(printf '%s' "$id" | sed -E 's/[-_. ]+(v?[0-9]|x86_64|amd64|aarch64|arm64).*$//')
  id=$(local_id "$id") || return 1
  echo "$id file-name"
}

# Print the version of the unpacked image $1, or nothing if it has none or it
# is not plain. Untrusted: only to be printed, never used in a path.
read_version() {
  local root=$1 f text v=""
  local dre=$'(^|\n)X-AppImage-Version=([^\n]*)'
  local mre='<release[^>]*[[:space:]]version="([^"]*)"'
  for f in "$root"/*.desktop; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    text=$(head -c 1048576 -- "$f" | tr -d '\0')
    [[ "$text" =~ $dre ]] && { v=${BASH_REMATCH[2]}; break; }
  done
  if [[ -z "$v" ]]; then
    for f in "$root"/usr/share/metainfo/*.xml "$root"/usr/share/appdata/*.xml; do
      [[ -f "$f" && ! -L "$f" ]] || continue
      text=$(head -c 1048576 -- "$f" | tr -d '\0')
      [[ "$text" =~ $mre ]] && { v=${BASH_REMATCH[1]}; break; }
    done
  fi
  [[ "$v" =~ ^[A-Za-z0-9._+~-]{1,64}$ ]] && printf '%s\n' "$v"
  return 0
}

# ── Extraction ───────────────────────────────────────────────────────────────

# Call this before any side effect. There is no fallback: the only other way to
# unpack an AppImage is to execute it.
need_unsquashfs() {
  command -v unsquashfs >/dev/null 2>&1 \
    || die "unsquashfs not found, install squashfs-tools"
}

# Unpack AppImage $1 to directory $2 without executing it, or only the paths
# matching the patterns that follow. Returns 2 if the file format is not
# supported, 1 if unpacking failed.
unsquash_image() {
  local off
  off=$(appimage_offset "$1") || return 2
  unsquashfs -q -f -o "$off" -d "$2" "$1" "${@:3}" >/dev/null || return 1
}

# Unpack image $1 to $2 only to read its metadata: all of it, or the paths
# matching the patterns that follow. Prints no errors.
unpack_metadata() {
  local rc=0
  unsquash_image "$@" 2>/dev/null || rc=$?
  # Read-only directories could not be deleted later.
  [[ ! -d "$2" ]] || chmod -R u+rwX "$2" || rc=1
  return "$rc"
}

# Extract AppImage $1 to $2/squashfs-root and check it. Keeps a squashfs-root
# that unpack_metadata has already put there.
extract_image() {
  local file=$1 tmp=$2 rc=0
  [[ -d "$tmp/squashfs-root" ]] || unsquash_image "$file" "$tmp/squashfs-root" || rc=$?
  ((rc != 1)) || die "unsquashfs failed"
  ((rc != 2)) || die "not a supported AppImage (no little-endian ELF header): $file"

  # Images may contain read-only directories, which could not be moved or deleted.
  [[ -d "$tmp/squashfs-root" ]] || die "extraction produced no files"
  chmod -R u+rwX,go-w "$tmp/squashfs-root"
  [[ -x "$tmp/squashfs-root/AppRun" ]] || die "extracted image has no executable AppRun"
}

# ── Installing versions ──────────────────────────────────────────────────────

# Copy the original image $1 to app.new in app directory $2.
stage_image() {
  local new="$2/app.new"
  rm -rf -- "$new"
  { cp -T -- "$1" "$new" && chmod u+rwx,go-w -- "$new"; } \
    || { rm -f -- "$new"; die "could not store the AppImage, nothing changed"; }
}

# Make app.new in directory $1 the current version and keep the previous one.
swap_in() {
  local dir=$1
  rm -rf -- "$dir/app.old"
  mv -T -- "$dir/app" "$dir/app.old"
  mv -T -- "$dir/app.new" "$dir/app" \
    || { mv -T -- "$dir/app.old" "$dir/app"; die "update failed, previous version restored"; }
}

# Compare what the installed ($1) and the new image ($2) say they are.
check_same_app() {
  if [[ -z "$1" || -z "$2" ]]; then
    warn "cannot check that this is the same app: no id in the metadata"
  elif [[ "$1" != "$2" ]]; then
    warn "this may be a DIFFERENT app: installed is $1, new file is $2"
  fi
}

# ── Prompts ──────────────────────────────────────────────────────────────────

# True only on an explicit yes. End of input counts as no, so a script without
# a terminal never agrees by accident.
prompt_yes() {
  ((!OPT_YES)) || return 0
  prompt_always "$1"
}

# Like prompt_yes, but --yes does not skip it.
prompt_always() {
  local ans=""
  read -r -n 1 -p "$1 [y/N] " ans || true
  [[ ! -t 0 ]] || echo   # -n 1 leaves the cursor on the prompt line
  [[ "$ans" == [yY] ]]
}

# ── Selecting an app by id or file ───────────────────────────────────────────

# Print what the user must confirm before $COMMAND uses app-id $1 that was not
# given in full. Prints nothing if the command does not delete, downgrade or
# grant anything (remove data-only and purge ask for the id itself).
confirm_text() {
  case "$COMMAND" in
    rollback) echo "Roll back $1 to its previous version?" ;;
    remove) [[ "$OPT_REMOVE" != app-only ]] || echo "Remove $1?" ;;
    config)
      if [[ "$OPT_CONFIG_VERB" == set ]]; then
        echo "Save $OPT_CONFIG_KEY=$OPT_CONFIG_VALUE for $1?"
      else
        echo "Reset ${OPT_CONFIG_KEY:-all saved settings} of $1?"
      fi
      ;;
  esac
}

# If OPT_ID is not the exact id of an app, replace it with the installed app it
# is part of. The first of these that matches anything decides, and more than one
# match in it is an error: the id without regard to case, a prefix, a part.
# Nothing matching leaves OPT_ID alone, so the usual "not installed" error shows.
# Only reads directory names, and writes nothing.
match_app_id() {
  local q=$OPT_ID ql=${OPT_ID,,} d name nl tier action
  local -a all=() hits=()
  [[ ! -d "$AIM_ROOT/$q" || -L "$AIM_ROOT/$q" ]] || return 0
  for d in "$AIM_ROOT"/*/; do
    d=${d%/}
    [[ -d "$d" && ! -L "$d" ]] || continue
    name=${d##*/}
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$name" != *..* ]] || continue
    [[ -e "$d/app" || -L "$d/app" || -e "$d/app.old" || -L "$d/app.old" ]] || continue
    all+=("$name")
  done
  ((${#all[@]})) || return 0
  for tier in same prefix part; do
    hits=()
    for name in "${all[@]}"; do
      nl=${name,,}
      case $tier in
        same) [[ "$nl" == "$ql" ]] ;;
        prefix) [[ "$nl" == "$ql"* ]] ;;
        part) [[ "$nl" == *"$ql"* ]] ;;
      esac && hits+=("$name")
    done
    ((${#hits[@]} == 0)) || break
  done
  ((${#hits[@]} > 0)) || return 0
  if ((${#hits[@]} > 1)); then
    echo "aim: apps matching '$q':" >&2
    printf '  %s\n' "${hits[@]}" >&2
    usage_error "'$q' matches more than one app"
  fi

  OPT_ID=${hits[0]}
  check_id "$OPT_ID"
  echo "aim: using app-id $OPT_ID (matched '$q')" >&2
  # The id could be any app's, and a script cannot see which one it got.
  if [[ "$COMMAND" == update ]]; then
    ((!OPT_YES)) || usage_error "update --yes needs the exact app-id, not '$q' ($OPT_ID matched)"
  elif [[ "$COMMAND" == remove && "$OPT_REMOVE" != app-only ]]; then
    usage_error "remove $OPT_REMOVE needs the exact app-id, not '$q' ($OPT_ID matched)"
  else
    action=$(confirm_text "$OPT_ID")
    [[ -z "$action" ]] || prompt_always "$action" || die "aborted, nothing changed"
  fi
}

# If an AppImage file was given in place of an app-id, set OPT_ID from it. The
# file is untrusted and can claim any id, so whatever deletes, downgrades or
# grants something needs the user's consent here.
resolve_target() {
  ((!OPT_FILE_DEFAULT)) \
    || echo "aim: using ${OPT_FILE@Q}, the only AppImage in the working directory" >&2
  if [[ "$OPT_MODE" == unsandboxed ]] && ((OPT_FILE_DEFAULT)); then
    prompt_yes "Add ${OPT_FILE@Q} UNSANDBOXED, with full access to your account?" \
      || die "aborted, nothing changed"
  fi
  # With a key, status is for scripts: "installed" must not say yes to a part.
  if [[ -n "$OPT_ID" && "$COMMAND" != add && -z "$OPT_STATUS_KEY" ]]; then
    match_app_id
  fi
  [[ "$COMMAND" != add && "$COMMAND" != update ]] || return 0
  [[ -n "$OPT_FILE" ]] || return 0

  local file=$OPT_FILE id src derived rc=0 tmp qtmp
  [[ -f "$file" ]] || die "no such file: $file"
  is_elf "$file" || die "not an AppImage (no ELF header): $file"
  need_unsquashfs
  tmp=$(mktemp -d)
  printf -v qtmp '%q' "$tmp"
  # shellcheck disable=SC2064
  trap "rm -rf -- $qtmp" EXIT
  # Only what derive_id reads. If the format is not supported (2), it uses the
  # file name, like add unsandboxed.
  unpack_metadata "$file" "$tmp/app" '*.desktop' \
    'usr/share/metainfo/*.xml' 'usr/share/appdata/*.xml' || rc=$?
  ((rc != 1)) || die "cannot read the metadata of $file, please pass the app-id"
  derived=$(derive_id "$tmp/app" "$file") \
    || die "cannot determine an app-id from $file, please pass one"
  [[ "$COMMAND" != run ]] || FILE_VERSION=$(read_version "$tmp/app")
  # Not left to the trap: run sets its own, or replaces this process.
  rm -rf -- "$tmp"
  trap - EXIT

  id=${derived% *} src=${derived##* }
  check_id "$id"
  if [[ ! -d "$AIM_ROOT/$id" ]]; then
    [[ "$COMMAND" != status ]] || ((!OPT_FILE_DEFAULT)) \
      || die "$id (from $src) is not installed; to see all apps, use aim.sh status --all"
    die "$id (from $src) is not installed; use aim.sh add, or pass the app-id (see aim.sh list)"
  fi
  OPT_ID=$id

  if [[ "$COMMAND" == run ]]; then
    echo "aim: running the installed $id (from $src), not the file itself" >&2
    return 0
  fi
  local action
  action=$(confirm_text "$id")
  echo "aim: using app-id $id (from $src)" >&2
  [[ -z "$action" ]] || prompt_yes "$action" || die "aborted, nothing changed"
}

# ── Command: add ─────────────────────────────────────────────────────────────

# Derive the id of a new app from its unpacked image $1 and AppImage file $2.
# Sets id and dir of the calling function.
pick_new_id() {
  local derived src
  derived=$(derive_id "$1" "$2") || die "cannot determine an app-id, please pass one"
  id=${derived% *} src=${derived##* }
  check_id "$id"
  ! is_file_arg "$id" || die "$id (from $src) looks like a file name, please pass an app-id"
  dir="$AIM_ROOT/$id"
  # The image picks this id, so it must not gain another app's data.
  [[ ! -e "$dir/app" ]] \
    || die "$id (from $src) is already added; use aim.sh update FILE $id, or pass a different app-id"
  [[ ! -e "$dir" && ! -L "$dir" ]] \
    || die "$id (from $src) has existing data in $dir; to let this AppImage use it, pass the app-id explicitly"
  echo "using app-id $id (from $src)"
}

cmd_add() {
  local file=$OPT_FILE id=$OPT_ID dir="" saved
  [[ -f "$file" ]] || die "no such file: $file"
  ((OPT_NO_DESKTOP)) || desktop_precheck
  need_unsquashfs
  if [[ -n "$id" ]]; then
    dir="$AIM_ROOT/$id"
    [[ ! -e "$dir/app" ]] || die "$id already added (to replace it: aim.sh update FILE $id)"
    # Otherwise a later rollback could swap in a version of the other mode.
    [[ ! -e "$dir/app.old" ]] \
      || die "$id has an interrupted update; run: aim.sh rollback $id (or remove it first)"
  fi
  if [[ "$OPT_MODE" == unsandboxed ]]; then
    add_unsandboxed "$file" "$id" "$dir"
    return 0
  fi

  local tmp qtmp
  tmp=$(mktemp -d)
  printf -v qtmp '%q' "$tmp"
  # shellcheck disable=SC2064
  trap "rm -rf -- $qtmp" EXIT

  extract_image "$file" "$tmp"

  [[ -n "$id" ]] || pick_new_id "$tmp/squashfs-root" "$file"

  mkdir -p "$dir"/{config,data,cache,state,runtime,tmp}
  mv "$tmp/squashfs-root" "$dir/app"
  echo "added $id -> $dir/app"
  saved=$(saved_settings "$dir")
  [[ -z "$saved" ]] || echo "saved settings apply: $saved"
  add_desktop_entry "$id"
}

# Store AppImage $1 as it is. Id $2 and app directory $3 are empty to derive them.
add_unsandboxed() {
  local file=$1 id=$2 dir=$3 saved
  is_elf "$file" || die "not an AppImage (no ELF header): $file"
  if [[ -z "$id" ]]; then
    local tmp qtmp
    tmp=$(mktemp -d)
    printf -v qtmp '%q' "$tmp"
    # shellcheck disable=SC2064
    trap "rm -rf -- $qtmp" EXIT
    unpack_metadata "$file" "$tmp/app" \
      || { warn "cannot read the image's metadata, using its file name"
           rm -rf -- "$tmp/app"; }
    pick_new_id "$tmp/app" "$file"
  fi
  mkdir -p -- "$dir"
  stage_image "$file" "$dir"
  mv -T -- "$dir/app.new" "$dir/app"
  echo "added $id -> $dir/app"
  warn "$id is UNSANDBOXED: it runs with full access to your account, files and network"
  saved=$(saved_settings "$dir")
  [[ -z "$saved" ]] || warn "saved settings do not apply to it: $saved"
  add_desktop_entry "$id"
}

# ── Command: update ──────────────────────────────────────────────────────────

cmd_update() {
  local file=$OPT_FILE id=$OPT_ID src="given" dir saved
  [[ -f "$file" ]] || die "no such file: $file"
  need_unsquashfs

  local tmp qtmp
  tmp=$(mktemp -d)
  printf -v qtmp '%q' "$tmp"
  # shellcheck disable=SC2064
  trap "rm -rf -- $qtmp" EXIT

  # An unsandboxed app is updated with the file itself, not with its contents.
  local target=$id target_src=$src rc=0
  if [[ -z "$id" ]]; then
    unpack_metadata "$file" "$tmp/squashfs-root" || rc=$?
    ((rc == 0)) || rm -rf -- "$tmp/squashfs-root"
    # If unpacking failed (1), extract_image reports it. If the format is not
    # supported (2), this uses the file name: it may be for an unsandboxed app.
    ((rc == 1)) || target=$(derive_id "$tmp/squashfs-root" "$file") || target=""
    target_src="from ${target##* }" target=${target% *}
    [[ -z "$target" ]] || check_id "$target"
  fi
  if [[ -n "$target" ]] && is_image "$AIM_ROOT/$target/app"; then
    # The image picked this id. Only the prompt keeps it from gaining full access.
    [[ -n "$id" ]] || ((!OPT_YES)) \
      || die "$target ($target_src) is unsandboxed; to update it with --yes, pass the app-id explicitly"
    update_unsandboxed "$file" "$target" "$target_src" "$tmp"
    return 0
  fi
  extract_image "$file" "$tmp"

  local new_ident old_ident
  new_ident=$(derive_id "$tmp/squashfs-root" "$file") || new_ident=""
  if [[ -z "$id" ]]; then
    [[ -n "$new_ident" ]] || die "cannot determine an app-id, please pass one"
    id=${new_ident% *} src="from ${new_ident##* }"
    check_id "$id"
  fi
  dir="$AIM_ROOT/$id"
  if [[ ! -e "$dir/app" ]]; then
    [[ ! -e "$dir/app.old" ]] || die "$id has an interrupted update; run: aim.sh rollback $id"
    die "$id ($src) is not installed; use aim.sh add, or pass the app-id (see aim.sh list)"
  fi
  # Handled above. Checked again because an update must never switch the mode.
  ! is_image "$dir/app" \
    || die "$id ($src) is unsandboxed; to update it, pass the app-id explicitly"

  # Updating to the same version would replace the rollback copy with a duplicate.
  if diff -rq --no-dereference "$dir/app" "$tmp/squashfs-root" >/dev/null 2>&1; then
    echo "$id is already this version, nothing changed"
    return 0
  fi

  # A file name proves nothing.
  [[ "$new_ident" != *" file-name" ]] || new_ident=""
  old_ident=$(derive_id "$dir/app" "") || old_ident=""
  new_ident=${new_ident% *} old_ident=${old_ident% *}
  check_same_app "$old_ident" "$new_ident"

  echo "Update $id ($src) from $file."
  saved=$(saved_settings "$dir")
  [[ -z "$saved" ]] || echo "Saved settings also apply to the new version: $saved"
  prompt_yes "The new version gets access to the app's existing data. Continue?" \
    || die "aborted, nothing changed"

  # Stage on the same filesystem, so that the swap itself is only renames.
  rm -rf -- "$dir/app.new"
  mv -- "$tmp/squashfs-root" "$dir/app.new" \
    || { rm -rf -- "$dir/app.new"; die "could not store the new version, nothing changed"; }
  swap_in "$dir"
  echo "updated $id (undo with: aim.sh rollback $id)"
  refresh_desktop_entry "$id"
}

# Print the id in the metadata of original image $1, unpacked to directory $2
# unless that exists.
image_ident() {
  local ident
  [[ -d "$2" ]] || unpack_metadata "$1" "$2" || return 1
  ident=$(derive_id "$2" "") || return 1
  echo "${ident% *}"
}

# Replace unsandboxed app $2 with AppImage $1. $3 says where the id is from; $4 is
# a temporary directory, with the image in squashfs-root if already unpacked.
update_unsandboxed() {
  local file=$1 id=$2 src=$3 tmp=$4 old_ident new_ident
  local dir="$AIM_ROOT/$id"
  is_elf "$file" || die "not an AppImage (no ELF header): $file"
  if cmp -s -- "$dir/app" "$file"; then
    echo "$id is already this version, nothing changed"
    return 0
  fi

  old_ident=$(image_ident "$dir/app" "$tmp/old") || old_ident=""
  new_ident=$(image_ident "$file" "$tmp/squashfs-root") || new_ident=""
  check_same_app "$old_ident" "$new_ident"

  echo "Update $id ($src) from $file."
  prompt_yes "$id is UNSANDBOXED: the new version gets full access to your account. Continue?" \
    || die "aborted, nothing changed"
  stage_image "$file" "$dir"
  swap_in "$dir"
  echo "updated $id (undo with: aim.sh rollback $id)"
  refresh_desktop_entry "$id"
}

# ── Command: rollback ────────────────────────────────────────────────────────

# Swap binaries with the previous version. Config and data are not touched.
cmd_rollback() {
  local id=$OPT_ID
  local dir="$AIM_ROOT/$id"
  [[ -d "$dir/app.old" ]] || is_image "$dir/app.old" || die "$id has no previous version"
  rm -rf -- "$dir/app.new"
  if [[ -e "$dir/app" ]]; then
    mv -T -- "$dir/app" "$dir/app.new"
    mv -T -- "$dir/app.old" "$dir/app" \
      || { mv -T -- "$dir/app.new" "$dir/app"; die "rollback failed, nothing changed"; }
    mv -T -- "$dir/app.new" "$dir/app.old"
    echo "rolled back $id (run rollback again to undo); config and data were not changed"
  else
    mv -T -- "$dir/app.old" "$dir/app"
    echo "restored $id after an interrupted update"
  fi
  refresh_desktop_entry "$id"
}

# ── Command: list ────────────────────────────────────────────────────────────

cmd_list() {
  [[ -d "$AIM_ROOT" ]] || return 0
  local d
  for d in "$AIM_ROOT"/*/; do
    case "$(app_mode "${d}app")" in
      sandboxed|unsandboxed) basename "$d" ;;
    esac
  done
  return 0
}

# ── Command: status ──────────────────────────────────────────────────────────

# Read-only, and must work without bwrap or AIM_ROOT. Prints no image metadata:
# that is untrusted text.

app_state() {
  case "$(app_mode "$1/app")" in
    sandboxed) echo "installed" ;;
    unsandboxed) echo "installed, UNSANDBOXED" ;;
    broken) echo "broken" ;;
    *) if [[ -e "$1/app.old" ]]; then echo "interrupted update"; else echo "data only"; fi ;;
  esac
}

# Print the raw value of status key $2 for the app in directory $1.
# Needs resolve_policy first.
status_value() {
  local dir=$1 on=0 mode
  mode=$(app_mode "$dir/app")
  case "$2" in
    dir) echo "$dir"; return 0 ;;
    installed) [[ "$mode" != *sandboxed ]] || on=1 ;;
    sandbox)
      [[ "$mode" == *sandboxed ]] || die "$OPT_ID is not installed"
      [[ "$mode" != sandboxed ]] || on=1
      ;;
    rollback) { [[ ! -d "$dir/app.old" ]] && ! is_image "$dir/app.old"; } || on=1 ;;
    desktop) ! owns_desktop_entry "$OPT_ID" || on=1 ;;
    *)
      # Neither yes nor no would be true: nothing is restricted or enforced.
      [[ "$mode" != unsandboxed ]] || die "$OPT_ID is unsandboxed, $2 does not apply"
      [[ "${POLICY[$2]}" != invalid ]] || die "$(invalid_setting "$dir" "$2")"
      echo "${POLICY[$2]}"
      return 0
      ;;
  esac
  if ((on)); then echo yes; else echo no; fi
}

status_line() { printf '  %-11s %s\n' "$1:" "$2"; }

status_app() {
  local dir=$1 key note state mode
  mode=$(app_mode "$dir/app")
  echo "$OPT_ID:"
  status_line dir "$dir"
  state=$(app_state "$dir")
  note=""
  case "$state" in
    "interrupted update") note=" ($state, run: aim.sh rollback $OPT_ID)" ;;
    installed*) ;;
    *) note=" ($state)" ;;
  esac
  status_line installed "$(status_value "$dir" installed)$note"
  case "$mode" in
    sandboxed) status_line sandbox yes ;;
    unsandboxed) status_line sandbox "NO (full access to your account)" ;;
  esac
  status_line rollback "$(status_value "$dir" rollback)"
  status_line desktop "$(status_value "$dir" desktop)"
  [[ "$mode" != unsandboxed ]] || return 0
  echo
  echo "sandbox settings:"
  for key in "${POLICY_KEYS[@]}"; do
    note=${POLICY_SOURCE[$key]}
    if [[ "${POLICY[$key]}" == invalid ]]; then
      note+=", run: aim.sh config reset $OPT_ID $key"
    elif [[ "$key" != net && "${POLICY[$key]}" == yes ]]; then
      "has_$key" || note+=", not found on this host"
    fi
    status_line "$key" "${POLICY[$key]} ($note)"
  done
}

status_all() {
  local d found=0
  echo "environment:"
  status_line root "$AIM_ROOT"
  if command -v bwrap >/dev/null 2>&1; then
    status_line bwrap yes
  else
    status_line bwrap "no (required by run)"
  fi
  if command -v unsquashfs >/dev/null 2>&1; then
    status_line unsquashfs yes
  else
    status_line unsquashfs "no (required by add, update, AppImage files given as <app>, and menu entries of unsandboxed apps)"
  fi
  echo
  echo "apps:"
  for d in "$AIM_ROOT"/*/; do
    [[ -d "$d" ]] || continue
    found=1
    printf '  %s (%s)\n' "$(basename -- "$d")" "$(app_state "${d%/}")"
  done
  ((found)) || echo "  (none)"
}

cmd_status() {
  if [[ -z "$OPT_ID" ]]; then
    status_all
    return 0
  fi
  local dir="$AIM_ROOT/$OPT_ID"
  [[ -d "$dir" ]] || die "unknown app: $OPT_ID"
  resolve_policy "$dir"
  if [[ -n "$OPT_STATUS_KEY" ]]; then
    status_value "$dir" "$OPT_STATUS_KEY"
  else
    status_app "$dir"
  fi
}

# ── Command: explore ─────────────────────────────────────────────────────────

# Open directory $1 in the default file manager. Does not return.
open_dir() {
  local path
  command -v xdg-open >/dev/null 2>&1 || die "xdg-open not found (package xdg-utils)"
  path=$(realpath -- "$1") || die "cannot resolve $1"
  exec xdg-open "$path"
}

cmd_explore() {
  local id=$OPT_ID
  local dir="$AIM_ROOT/$id"
  [[ -d "$dir" ]] || die "unknown app: $id"
  # It may have one, left by a sandboxed app of the same id.
  [[ "$(app_mode "$dir/app")" != unsandboxed ]] \
    || die "$id is unsandboxed, it does not use its data directory"
  [[ -d "$dir/data" ]] || die "$id has no data directory; run creates it"
  open_dir "$dir/data"
}

# ── Command: remove ──────────────────────────────────────────────────────────

cmd_remove() {
  local id=$OPT_ID
  local dir="$AIM_ROOT/$id"
  [[ -d "$dir" ]] || die "unknown app: $id"
  local home_note=""
  if is_image "$dir/app" || is_image "$dir/app.old"; then
    home_note="note: $id ran unsandboxed; files it created elsewhere, e.g. in your home, are not deleted"
  fi
  if [[ "$OPT_REMOVE" != app-only ]]; then
    # The sandbox would lose its files under it. run holds the same lock.
    command -v flock >/dev/null 2>&1 || die "flock not found"
    exec 9<"$dir"
    flock -n 9 || die "$id is running"
    # Not prompt_yes: this cannot be undone, so a reflexive "y" must not do.
    local ans=""
    read -r -p "Delete ALL data for $id in $dir? Type the app-id to confirm: " ans || true
    [[ "$ans" == "$id" ]] || die "aborted"
  fi
  case "$OPT_REMOVE" in
    purge)
      delete_desktop_entry "$id"
      rm -rf -- "$dir"
      echo "purged $id"
      ;;
    data-only)
      rm -rf -- "$dir"/{config,data,cache,state,runtime,tmp,policy}
      echo "deleted the data and saved settings of $id (the app is kept)"
      ;;
    app-only)
      # A saved net or x11 grants more than its default, so it must not wait
      # for whatever is added under this id next. The others are kept: dropping
      # a saved "audio no" would turn audio back on.
      local key val rc saved
      for key in net x11; do
        rc=0
        val=$(read_saved "$dir" "$key") || rc=$?
        if ((rc != 1)) && [[ -d "$dir/policy" && ! -L "$dir/policy" ]]; then
          rm -rf -- "$dir/policy/$key"
          echo "forgot saved setting $key=${val:-invalid}"
        fi
      done
      delete_desktop_entry "$id"
      rm -rf -- "$dir/app" "$dir/app.old" "$dir/app.new"
      echo "removed binaries of $id (data kept in $dir; to delete it: aim.sh remove data-only $id)"
      saved=$(saved_settings "$dir")
      [[ -z "$saved" ]] || echo "kept saved settings: $saved"
      ;;
  esac
  [[ -z "$home_note" ]] || echo "$home_note"
}

# ── Sandbox policy ───────────────────────────────────────────────────────────

# Print the saved setting $2 of the app in directory $1. Returns 1 if there is
# none and 2 if it is invalid. Callers must not treat invalid as unset: most
# defaults are yes, so a damaged "no" would silently grant access.
# The file is compared, not read, since bash drops NUL bytes from input.
read_saved() {
  local p="$1/policy" f="$1/policy/$2" v
  [[ -e "$p" || -L "$p" ]] || return 1
  # Without search permission every file in it would look absent.
  [[ -d "$p" && ! -L "$p" && -x "$p" ]] || return 2
  [[ -e "$f" || -L "$f" ]] || return 1
  [[ -f "$f" && ! -L "$f" && -r "$f" ]] || return 2
  for v in yes no; do
    if cmp -s -- "$f" <(echo "$v"); then
      echo "$v"
      return 0
    fi
  done
  return 2
}

invalid_setting() {
  if [[ -d "$1/policy" && ! -L "$1/policy" ]]; then
    echo "invalid saved setting $1/policy/$2; run: aim.sh config reset $OPT_ID $2"
  else
    echo "$1/policy is not a directory; run: aim.sh config reset $OPT_ID"
  fi
}

# Set POLICY and POLICY_SOURCE for the app in directory $1: flag, then saved
# setting, then default. An invalid saved setting wins over a flag, so that it
# gets noticed. Must not write to disk.
resolve_policy() {
  local key saved rc
  for key in "${POLICY_KEYS[@]}"; do
    rc=0
    saved=$(read_saved "$1" "$key") || rc=$?
    if ((rc == 2)); then
      POLICY[$key]=invalid POLICY_SOURCE[$key]=saved
    elif [[ -n "${OPT_POLICY[$key]:-}" ]]; then
      POLICY[$key]=${OPT_POLICY[$key]} POLICY_SOURCE[$key]=flag
    elif ((rc == 0)); then
      POLICY[$key]=$saved POLICY_SOURCE[$key]=saved
    else
      POLICY[$key]=${POLICY_DEFAULT[$key]} POLICY_SOURCE[$key]=default
    fi
  done
}

# Print the saved settings in directory $1 as "net=yes audio=no", if any.
saved_settings() {
  local key saved rc out=""
  for key in "${POLICY_KEYS[@]}"; do
    rc=0
    saved=$(read_saved "$1" "$key") || rc=$?
    ((rc != 1)) || continue
    out+="${out:+ }$key=${saved:-invalid}"
  done
  echo "$out"
}

# Host resources the policy can expose. Shared by run and status, so that both
# always agree on what is available.
host_runtime_dir() { echo "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; }
has_wayland()  { [[ -S "$(host_runtime_dir)/${WAYLAND_DISPLAY:-wayland-0}" ]]; }
has_pipewire() { [[ -S "$(host_runtime_dir)/pipewire-0" ]]; }
has_pulse()    { [[ -S "$(host_runtime_dir)/pulse/native" ]]; }
has_audio()    { has_pipewire || has_pulse; }
has_gpu()      { [[ -d /dev/dri ]]; }

# Local displays only (":N" or ":N.M"): the sandbox has no network, so a TCP
# display could not be reached. Prints the display number.
x11_display_number() {
  local re='^:([0-9]+)(\.[0-9]+)?$'
  [[ "${DISPLAY:-}" =~ $re ]] && echo "${BASH_REMATCH[1]}"
}
has_x11() {
  local n
  n=$(x11_display_number) && [[ -S "/tmp/.X11-unix/X$n" ]]
}
# True if xauth finds a cookie for the display. Read-only.
x11_cookie_available() {
  command -v xauth >/dev/null 2>&1 \
    && [[ -n "$(xauth nlist "$DISPLAY" 2>/dev/null)" ]]
}
# Write only the cookie of this display to $1, valid for any host name (the
# sandbox has its own). Never bind the user's whole Xauthority file.
write_x11_cookie() {
  local data
  data=$(xauth nlist "$DISPLAY" | sed 's/^..../ffff/') || return 1
  (umask 077; : > "$1"; echo "$data" | xauth -f "$1" nmerge - 2>/dev/null) \
    && [[ -s "$1" ]]
}

# Set SANDBOX_ARGS for the app in $1, from POLICY (see resolve_policy).
# Must not write to disk: --dry-run depends on it.
build_sandbox_args() {
  local dir=$1 host_rt rt
  host_rt=$(host_runtime_dir)

  rt="/run/user/$(id -u)"
  local -a args=(
    --unshare-all --die-with-parent --new-session
    --clearenv
    --ro-bind /usr /usr
    --proc /proc
    --dev /dev
    --tmpfs /run
    --dir "$rt"
    --perms 0700 --tmpfs "$rt"
    --bind "$dir/tmp" /tmp
    --ro-bind "$dir/app" /app
    --dir "$SANDBOX_HOME"
    --bind "$dir/config" "$SANDBOX_HOME/.config"
    --bind "$dir/data"   "$SANDBOX_HOME/.local/share"
    --bind "$dir/cache"  "$SANDBOX_HOME/.cache"
    --bind "$dir/state"  "$SANDBOX_HOME/.local/state"
    --setenv HOME "$SANDBOX_HOME"
    --setenv XDG_CONFIG_HOME "$SANDBOX_HOME/.config"
    --setenv XDG_DATA_HOME "$SANDBOX_HOME/.local/share"
    --setenv XDG_CACHE_HOME "$SANDBOX_HOME/.cache"
    --setenv XDG_STATE_HOME "$SANDBOX_HOME/.local/state"
    --setenv XDG_RUNTIME_DIR "$rt"
    --setenv TMPDIR /tmp
    --setenv PATH /app/usr/bin:/usr/local/bin:/usr/bin:/bin
    --setenv APPDIR /app
    --setenv LANG "${LANG:-C.UTF-8}"
  )

  # Also at its host path: a file dropped on the app arrives as that path. File
  # managers may send it with symlinks resolved or not, so mount both.
  local data_path data_real
  data_path=$(realpath -ms -- "$dir/data") || die "cannot resolve $dir/data"
  data_real=$(realpath -m -- "$dir/data") || die "cannot resolve $dir/data"
  args+=(--bind "$dir/data" "$data_path")
  [[ "$data_real" == "$data_path" ]] || args+=(--bind "$dir/data" "$data_real")

  # Merged-/usr layouts use symlinks; otherwise bind the real dirs.
  local p
  for p in bin sbin lib lib32 lib64; do
    if [[ -L /$p ]]; then
      args+=(--symlink "$(readlink "/$p")" "/$p")
    elif [[ -d /$p ]]; then
      args+=(--ro-bind "/$p" "/$p")
    fi
  done

  # Minimal /etc.
  local e
  for e in ld.so.cache ld.so.conf ld.so.conf.d fonts ssl/certs localtime \
           alternatives; do
    [[ -e /etc/$e ]] && args+=(--ro-bind "/etc/$e" "/etc/$e")
  done
  [[ -e /etc/ssl/certs ]] && [[ -d /etc/ca-certificates ]] \
    && args+=(--ro-bind /etc/ca-certificates /etc/ca-certificates)

  if [[ "${POLICY[net]}" == yes ]]; then
    args+=(--share-net)
    [[ -e /etc/resolv.conf ]] && args+=(--ro-bind /etc/resolv.conf /etc/resolv.conf)
  fi

  if [[ "${POLICY[wayland]}" == yes ]]; then
    local wd="${WAYLAND_DISPLAY:-wayland-0}"
    if has_wayland; then
      args+=(--ro-bind "$host_rt/$wd" "$rt/$wd" --setenv WAYLAND_DISPLAY "$wd")
    else
      warn "wayland socket $host_rt/$wd not found"
    fi
  fi

  # Only the one socket, never /tmp/.X11-unix: other displays stay hidden.
  # The cookie file is written by cmd_run, outside every mounted directory.
  if [[ "${POLICY[x11]}" == yes ]]; then
    if has_x11; then
      local xn
      xn=$(x11_display_number)
      args+=(--ro-bind "/tmp/.X11-unix/X$xn" "/tmp/.X11-unix/X$xn"
             --setenv DISPLAY ":$xn")
      if x11_cookie_available; then
        args+=(--ro-bind "$dir/runtime/Xauthority" "$rt/Xauthority"
               --setenv XAUTHORITY "$rt/Xauthority")
      fi
    else
      warn "no local X11 socket for DISPLAY='${DISPLAY:-}'"
    fi
  fi

  if [[ "${POLICY[audio]}" == yes ]]; then
    local found=0
    if has_pipewire; then
      args+=(--ro-bind "$host_rt/pipewire-0" "$rt/pipewire-0"); found=1
    fi
    if has_pulse; then
      args+=(--dir "$rt/pulse" --ro-bind "$host_rt/pulse/native" "$rt/pulse/native"
             --setenv PULSE_SERVER "unix:$rt/pulse/native"); found=1
    fi
    ((found)) || warn "no PipeWire/Pulse socket found in $host_rt"
  fi

  if [[ "${POLICY[gpu]}" == yes ]]; then
    if has_gpu; then
      args+=(--dev-bind /dev/dri /dev/dri)
      [[ -d /sys/dev/char ]] && args+=(--ro-bind /sys/dev/char /sys/dev/char)
      [[ -d /sys/devices ]] && args+=(--ro-bind /sys/devices /sys/devices)
    else
      warn "/dev/dri not found"
    fi
  fi

  SANDBOX_ARGS=("${args[@]}" --chdir "$SANDBOX_HOME" /app/AppRun "${APP_ARGS[@]}")
}

# ── Command: config ──────────────────────────────────────────────────────────

# Settings live in policy/, which is never mounted. They must not move to
# config/: the app can write there, and could grant itself network access.
cmd_config() {
  local id=$OPT_ID key=$OPT_CONFIG_KEY value=$OPT_CONFIG_VALUE
  local dir="$AIM_ROOT/$id"
  local p="$dir/policy"
  [[ -d "$dir" ]] || die "unknown app: $id"
  if [[ -n "$key" && ( -e "$p" || -L "$p" ) ]]; then
    [[ -d "$p" && ! -L "$p" ]] \
      || die "$p is not a directory; run: aim.sh config reset $id"
  fi

  if [[ "$OPT_CONFIG_VERB" == set ]]; then
    case "$(app_mode "$dir/app")" in
      sandboxed) ;;
      unsandboxed) die "$id is unsandboxed, settings do not apply to it" ;;
      *) die "$id is not installed (aim.sh add)" ;;
    esac
    local tmp
    mkdir -p -- "$p"
    tmp=$(mktemp "$p/.new.XXXXXX")
    # Rename, so that a run never sees a half-written setting.
    { echo "$value" > "$tmp" && mv -fT -- "$tmp" "$p/$key"; } \
      || { rm -f -- "$tmp"; die "could not save $key"; }
    echo "$id: saved $key=$value"
    [[ "$key=$value" != net=yes ]] \
      || echo "every run of $id now has network access, unless --no-net is given"
    [[ "$key=$value" != x11=yes ]] \
      || echo "every run of $id now has X11 access, unless --no-x11 is given"
    return 0
  fi

  local saved
  saved=$(saved_settings "$dir")
  # Without a key this also repairs a policy that is not a directory.
  rm -rf -- "$p${key:+/$key}"
  if [[ -n "$key" ]]; then
    echo "$id: $key is back to its default (${POLICY_DEFAULT[$key]})"
  elif [[ -n "$saved" ]]; then
    echo "$id: forgot saved settings: $saved"
  else
    echo "$id has no saved settings"
  fi
}

# ── Command: desktop ─────────────────────────────────────────────────────────

# Entries are generated, never copied from the image: the host runs whatever
# they contain, outside the sandbox. What does come from the image (name, window
# class, icon) is untrusted and gets checked here.

script_path() { realpath -- "${BASH_SOURCE[0]}"; }

# The directory of the menu entries, shared with other programs.
desktop_dir() {
  local base=${XDG_DATA_HOME:-}
  [[ "$base" == /* ]] || base="$HOME/.local/share"
  echo "$base/applications"
}

# The prefix keeps an image that claims, say, org.kde.dolphin from replacing the
# menu entry of the real one.
desktop_file() { echo "$(desktop_dir)/aim-$1.desktop"; }

# True if the entry of app $1 was written by us for this very app directory.
# Another AIM_ROOT may have an app with the same id.
owns_desktop_entry() {
  local f
  f=$(desktop_file "$1")
  [[ -f "$f" && ! -L "$f" ]] \
    && grep -qxF -- "X-AIM-Dir=$(realpath -m -- "$AIM_ROOT/$1")" "$f"
}

# Refuse paths that would need .desktop escaping. "=" is out because env would
# take a script path containing it for a variable.
check_desktop_path() {
  local LC_ALL=C
  local re='^/[A-Za-z0-9 _./@+,:~-]*$'
  [[ "$1" =~ $re ]] || die "cannot use this path in a desktop entry: $1"
}

# Print the real path of $2 if it is a regular file inside image $1. Links in an
# image can point at any host file.
image_file() {
  local root real
  root=$(realpath -e -- "$1") || return 1
  real=$(realpath -e -- "$2" 2>/dev/null) || return 1
  [[ -f "$real" && "$real" == "$root"/* ]] || return 1
  echo "$real"
}

# Print the first value of key $2 in the main group of desktop file $1.
desktop_value() {
  local line group="" re="^$2[[:space:]]*=[[:space:]]*(.*)$"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%"${line##*[![:space:]]}"}
    if [[ "$line" == "["* ]]; then
      group=$line
    elif [[ "$group" == "[Desktop Entry]" && "$line" =~ $re ]]; then
      echo "${BASH_REMATCH[1]}"
      return 0
    fi
  done < <(head -c 65536 -- "$1" | tr -d '\0')
}

is_plain_name() {
  local LC_ALL=C
  [[ -n "$1" && ${#1} -le 64 && "$1" != *[!\ -~]* && "$1" != *\\* ]]
}

is_window_class() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9_.-]+$ ]]
}

# The desktop shell decodes the icon outside the sandbox, so accept only PNG
# files of moderate size.
is_small_png() {
  local size head w h
  size=$(stat -c %s -- "$1") || return 1
  ((size <= 1048576)) || return 1
  head=$(od -An -v -tx1 -N16 -- "$1" | tr -d ' \n')
  [[ "$head" == 89504e470d0a1a0a0000000d49484452 ]] || return 1
  read -r w h < <(od -An -v -tu4 --endian=big -j16 -N8 -- "$1") || return 1
  [[ -n "$w" && -n "$h" ]] || return 1
  ((w > 0 && w <= 1024 && h > 0 && h <= 1024))
}

# Write the entry and icon of installed app $1. Handles every error itself,
# since "set -e" is off when the caller tests the result.
write_desktop_entry() {
  local id=$1 entry dir root script
  entry=$(desktop_file "$id")
  if [[ -e "$entry" || -L "$entry" ]] && ! owns_desktop_entry "$id"; then
    die "$entry was not created for this app in $AIM_ROOT, leaving it alone; if you moved that directory, delete the entry and run: aim.sh desktop add $id"
  fi
  root=$(realpath -m -- "$AIM_ROOT") || die "cannot resolve $AIM_ROOT"
  dir=$(realpath -e -- "$AIM_ROOT/$id") || die "cannot resolve $AIM_ROOT/$id"
  script=$(script_path) || die "cannot resolve the path of this script"
  check_desktop_path "$dir"
  check_desktop_path "$root"
  check_desktop_path "$script"

  local exec="\"$script\" run --gui-errors $id"
  [[ "$root" == "$(realpath -m -- "$HOME/.var/img")" ]] \
    || exec="env \"AIM_ROOT=$root\" $exec"

  # An original image is unpacked for its metadata. The trap is safe to set:
  # callers have none, or call this in a subshell.
  local img="$dir/app" suffix="AppImage" meta qmeta
  if is_image "$img"; then
    need_unsquashfs
    suffix="AppImage, unsandboxed"
    meta=$(mktemp -d) || die "could not create a temporary directory"
    printf -v qmeta '%q' "$meta"
    # shellcheck disable=SC2064
    trap "rm -rf -- $qmeta" EXIT
    unpack_metadata "$img" "$meta/app" \
      || { warn "cannot read the image's metadata, using a generic name and icon"
           rm -rf -- "$meta/app"; }
    img="$meta/app"
  fi

  local f real name="" class=""
  for f in "$img"/*.desktop; do
    real=$(image_file "$img" "$f") || continue
    name=$(desktop_value "$real" Name)
    class=$(desktop_value "$real" StartupWMClass)
    is_window_class "$class" || class=$(basename -- "$f" .desktop)
    break
  done
  is_plain_name "$name" || name=$id
  is_window_class "$class" || class=$id

  local tmp icon=application-x-executable
  for f in "$img"/.DirIcon "$img"/*.png; do
    real=$(image_file "$img" "$f") || continue
    is_small_png "$real" || continue
    tmp=$(mktemp "$dir/.icon.XXXXXX") || die "could not store the icon"
    { cat -- "$real" > "$tmp" && mv -fT -- "$tmp" "$dir/icon.png"; } \
      || { rm -f -- "$tmp"; die "could not store the icon"; }
    icon="$dir/icon.png"
    break
  done
  [[ "$icon" == /* ]] || rm -f -- "$dir/icon.png"

  mkdir -p -- "${entry%/*}" || die "could not create ${entry%/*}"
  tmp=$(mktemp "${entry%/*}/.aim.XXXXXX") || die "could not write $entry"
  {
    cat > "$tmp" <<EOF && chmod 644 -- "$tmp" && mv -fT -- "$tmp" "$entry"
[Desktop Entry]
Type=Application
Name=$name ($suffix)
Exec=$exec
Icon=$icon
Terminal=false
StartupNotify=false
StartupWMClass=$class
X-AIM-Dir=$dir
EOF
  } || { rm -f -- "$tmp"; die "could not write $entry"; }
}

# Fail before add changes anything if the menu entry could never be written.
desktop_precheck() {
  local root script
  if ! { root=$(realpath -m -- "$AIM_ROOT") && script=$(script_path); }; then
    die "cannot resolve the paths for a menu entry; pass --no-desktop to skip it"
  fi
  (check_desktop_path "$root" && check_desktop_path "$script") \
    || die "pass --no-desktop to add the app without a menu entry"
}

# After add, which has succeeded by now: only warn on errors.
add_desktop_entry() {
  ((!OPT_NO_DESKTOP)) || return 0
  if (write_desktop_entry "$1"); then
    echo "wrote $(desktop_file "$1")"
  else
    warn "could not add the menu entry of $1; to retry: aim.sh desktop add $1"
  fi
}

# After a version swap, which has succeeded by now: only warn on errors.
refresh_desktop_entry() {
  owns_desktop_entry "$1" || return 0
  (write_desktop_entry "$1") || warn "could not refresh the menu entry of $1"
}

# Delete the entry and icon of app $1, if they are ours.
delete_desktop_entry() {
  local entry
  entry=$(desktop_file "$1")
  if owns_desktop_entry "$1"; then
    rm -f -- "$entry"
    echo "deleted $entry"
  fi
  rm -f -- "$AIM_ROOT/$1/icon.png"
}

# Rewrite the entries of all installed apps that have one. An app that fails does
# not keep the others from being refreshed.
refresh_all_desktop_entries() {
  local id entry found=0 failed=0
  local -a ids
  mapfile -t ids < <(cmd_list)
  for id in "${ids[@]}"; do
    (check_id "$id") || { failed=1; continue; }
    entry=$(desktop_file "$id")
    if owns_desktop_entry "$id"; then
      found=1
      # A subshell: it may die, and sets a trap.
      if (write_desktop_entry "$id"); then
        echo "wrote $entry"
      else
        warn "could not refresh the menu entry of $id"
        failed=1
      fi
    elif [[ -e "$entry" || -L "$entry" ]]; then
      warn "$entry was not created for $id in $AIM_ROOT, skipping it"
    fi
  done
  ((found)) || echo "no menu entries to refresh"
  ((!failed)) || die "not all menu entries were refreshed"
}

cmd_desktop() {
  local id=$OPT_ID entry
  if ((OPT_ALL)); then
    refresh_all_desktop_entries
    return 0
  fi
  if [[ "$OPT_DESKTOP_VERB" == explore ]]; then
    entry=$(desktop_dir)
    [[ -d "$entry" ]] || die "there are no menu entries yet: no directory $entry"
    open_dir "$entry"
  fi
  entry=$(desktop_file "$id")
  if [[ "$OPT_DESKTOP_VERB" == add || "$OPT_DESKTOP_VERB" == refresh ]]; then
    [[ "$(app_mode "$AIM_ROOT/$id/app")" == *sandboxed ]] || die "$id is not installed (aim.sh add)"
    [[ "$OPT_DESKTOP_VERB" == add || -e "$entry" || -L "$entry" ]] \
      || die "$id has no menu entry; to add one: aim.sh desktop add $id"
    write_desktop_entry "$id"
    echo "wrote $entry"
  elif owns_desktop_entry "$id"; then
    delete_desktop_entry "$id"
  elif [[ -e "$entry" || -L "$entry" ]]; then
    die "$entry was not created for this app, leaving it alone"
  else
    echo "$id has no menu entry"
  fi
}

# ── Command: run ─────────────────────────────────────────────────────────────

cmd_run() {
  local id=$OPT_ID
  local dir="$AIM_ROOT/$id"
  case "$(app_mode "$dir/app")" in
    sandboxed) ;;
    unsandboxed) run_unsandboxed "$id" "$dir"; return 0 ;;
    *) die "$id is not installed (aim.sh add)" ;;
  esac

  # Only sandboxed apps: reading an unsandboxed one's version needs an unpack.
  if [[ -n "$FILE_VERSION" ]]; then
    local installed
    installed=$(read_version "$dir/app")
    if [[ -n "$installed" && "$installed" != "$FILE_VERSION" ]]; then
      echo "aim: file is $FILE_VERSION, installed is $installed; running installed. To switch: aim.sh update" >&2
    fi
  fi

  local key
  resolve_policy "$dir"
  for key in "${POLICY_KEYS[@]}"; do
    [[ "${POLICY[$key]}" != invalid ]] || die "$(invalid_setting "$dir" "$key")"
  done
  if [[ "${POLICY[net]} ${POLICY_SOURCE[net]}" == "yes saved" ]]; then
    echo "aim: network access allowed by saved setting" >&2
  fi
  if [[ "${POLICY[x11]} ${POLICY_SOURCE[x11]}" == "yes saved" ]]; then
    echo "aim: X11 access allowed by saved setting" >&2
  fi

  if ((OPT_DRY_RUN)); then
    build_sandbox_args "$dir"
    printf 'bwrap'
    printf ' %q' "${SANDBOX_ARGS[@]}"
    printf '\n'
    return 0
  fi
  command -v bwrap >/dev/null 2>&1 || die "bwrap not found"
  command -v flock >/dev/null 2>&1 || die "flock not found"

  # One instance at a time: they would wipe each other's tmp. Must come before
  # the trap, which would do just that when a second instance gives up.
  exec 9<"$dir"
  flock -n 9 || die "$id is already running"

  # Expand the path now: $dir is local and gone by the time EXIT fires.
  local qdir
  printf -v qdir '%q' "$dir"
  # shellcheck disable=SC2064
  trap "rm -rf -- $qdir/runtime $qdir/tmp" EXIT

  # Temporary dirs start empty and are wiped on exit.
  rm -rf -- "$dir/runtime" "$dir/tmp"
  ((!OPT_CLEAR_CACHE)) || rm -rf -- "$dir/cache"
  mkdir -p "$dir"/{config,data,cache,state,runtime,tmp}

  if [[ "${POLICY[x11]}" == yes ]] && has_x11 && x11_cookie_available; then
    write_x11_cookie "$dir/runtime/Xauthority" || die "could not write the X11 cookie"
  fi

  build_sandbox_args "$dir"
  # No exec: the trap must run after the app exits.
  # Close the lock: it is a handle on $dir, which the app must not inherit.
  bwrap "${SANDBOX_ARGS[@]}" 9<&-
}

# Run an original image directly, with the caller's environment and directory.
# Only apps added with add unsandboxed may get here.
run_unsandboxed() {
  local id=$1 dir=$2
  ((${#OPT_POLICY[@]} == 0 && !OPT_CLEAR_CACHE)) \
    || die "$id is unsandboxed, sandbox options and --clear-cache do not apply to it"
  local -a cmd=("$dir/app" "${APP_ARGS[@]}")
  if ((OPT_DRY_RUN)); then
    printf '%q' "${cmd[0]}"
    ((${#cmd[@]} == 1)) || printf ' %q' "${cmd[@]:1}"
    printf '\n'
    return 0
  fi
  # Unlike bwrap, exec is fine here: there is no lock and nothing to clean up.
  exec "${cmd[@]}"
}

# ── Command: aliases ─────────────────────────────────────────────────────────

# The trailing marker tells our line apart from an alias the user wrote.
ALIAS_RE='^alias aim=.* # aim-alias$'

# Quoted twice: the alias body is parsed again when it runs, so quote the path
# for that, then wrap the result in single quotes for the definition.
alias_line() {
  local q
  printf -v q '%q' "$(script_path)"
  q=${q//\'/\'\\\'\'}   # a literal ' in the path must not end the wrapper
  printf "alias aim='%s' # aim-alias\n" "$q"
}

cmd_add_alias() {
  local line rc added=0
  line=$(alias_line)
  for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    if [[ ! -f "$rc" ]]; then
      echo "skipping $rc (not found)"
    elif grep -qxF -- "$line" "$rc"; then
      echo "alias already in $rc"
    elif grep -q -- "$ALIAS_RE" "$rc"; then
      warn "the alias in $rc points to another path; run --remove-alias, then --add-alias"
    elif prompt_yes "Add the alias \"aim\" to $rc?"; then
      # Do not join our line to an unterminated last one.
      [[ -z "$(tail -c 1 -- "$rc")" ]] || echo >> "$rc"
      printf '%s\n' "$line" >> "$rc"
      echo "added alias to $rc"
      added=1
    else
      echo "skipped $rc"
    fi
  done
  ((!added)) || echo "open a new shell to use it"
}

cmd_remove_alias() {
  local rc
  for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    if [[ ! -f "$rc" ]] || ! grep -q -- "$ALIAS_RE" "$rc"; then
      echo "no alias in $rc"
    elif prompt_yes "Remove the alias \"aim\" from $rc?"; then
      # Startup files are often symlinks into a dotfiles repo; keep the link.
      sed -i --follow-symlinks "/$ALIAS_RE/d" "$rc"
      echo "removed alias from $rc"
    else
      echo "skipped $rc"
    fi
  done
}

# ── Main ─────────────────────────────────────────────────────────────────────

main() {
  parse_args "$@"
  resolve_target
  case "$COMMAND" in
    add) cmd_add ;;
    update) cmd_update ;;
    rollback) cmd_rollback ;;
    run) cmd_run ;;
    config) cmd_config ;;
    desktop) cmd_desktop ;;
    list) cmd_list ;;
    status) cmd_status ;;
    explore) cmd_explore ;;
    remove) cmd_remove ;;
    --add-alias) cmd_add_alias ;;
    --remove-alias) cmd_remove_alias ;;
    help) if [[ -n "$OPT_HELP_TOPIC" ]]; then command_usage "$OPT_HELP_TOPIC"; else usage; fi ;;
    *) die "unhandled command: $COMMAND (internal bug)" ;;
  esac
}

main "$@"
