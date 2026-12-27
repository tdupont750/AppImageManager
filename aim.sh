#!/usr/bin/env bash
# aim.sh - AppImageMan: run untrusted AppImages in a bubblewrap sandbox.
# See README.md for usage and the sandbox policy.
#
# Storage: ~/.var/img/<id>/{app,app.old,config,data,cache,state,runtime,tmp}
# (~/.var/app is reserved for Flatpak.)
#
# Future work: separate unprivileged Linux account, seccomp, landlock,
# resource limits, X11/D-Bus (deliberately not supported).

set -euo pipefail

AIM_ROOT="${AIM_ROOT:-$HOME/.var/img}"
SANDBOX_HOME=/home/sandbox

die()  { echo "aim: $*" >&2; exit 1; }
warn() { echo "aim: warning: $*" >&2; }

usage() {
  cat <<'EOF'
Usage:
  aim.sh add <file.AppImage> [app-id]
  aim.sh update <file.AppImage> [app-id] [--yes]
  aim.sh rollback <app-id>
  aim.sh run <app-id> [--net] [--no-wayland] [--no-audio] [--no-gpu]
                      [--clear-cache] [--dry-run] [-- app args...]
  aim.sh list
  aim.sh remove <app-id> [--purge-data]

app-id: reverse-DNS style, e.g. com.example.App
If add or update is given no app-id, it is taken from the AppImage's metadata.
Network is disabled unless --net is given.
EOF
}

check_id() {
  [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "invalid app-id: '${1:-}'"
  [[ "$1" != *..* ]] || die "invalid app-id: '$1'"
}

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

# SquashFS offset of a type-2 AppImage = end of the ELF (ELF64 LE only).
appimage_offset() {
  local f=$1 magic class
  magic=$(od -An -c -N4 "$f" | tr -d ' ')
  [[ "$magic" == '177ELF' ]] || return 1
  class=$(od -An -tu1 -j4 -N1 "$f" | tr -d ' ')
  [[ "$class" == 2 ]] || return 1
  local shoff shentsize shnum
  shoff=$(le_uint 40 8 "$f")
  shentsize=$(le_uint 58 2 "$f")
  shnum=$(le_uint 60 2 "$f")
  echo $((shoff + shentsize * shnum))
}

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

# Extract AppImage $1 to $2/squashfs-root and check it.
extract_image() {
  local file=$1 tmp=$2
  local off=""
  if command -v unsquashfs >/dev/null 2>&1 && off=$(appimage_offset "$file"); then
    unsquashfs -q -f -o "$off" -d "$tmp/squashfs-root" "$file" >/dev/null \
      || die "unsquashfs failed"
  else
    warn "unsquashfs or ELF64 not available: running the AppImage UNSANDBOXED to extract it"
    local copy="$tmp/img"
    cp -- "$file" "$copy"
    chmod u+x "$copy"
    (cd "$tmp" && "$copy" --appimage-extract >/dev/null) || die "extraction failed"
  fi

  # Images may contain read-only directories, which could not be moved or deleted.
  [[ -d "$tmp/squashfs-root" ]] || die "extraction produced no files"
  chmod -R u+rwX,go-w "$tmp/squashfs-root"
  [[ -x "$tmp/squashfs-root/AppRun" ]] || die "extracted image has no executable AppRun"
}

cmd_add() {
  local file=${1:-} id="" src="" dir=""
  [[ -f "$file" ]] || die "no such file: $file"
  if (($# >= 2)); then
    id=$2
    check_id "$id"
    dir="$AIM_ROOT/$id"
    [[ ! -e "$dir/app" ]] || die "$id already added (to replace it: aim.sh update FILE $id)"
  fi

  local tmp
  tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT

  extract_image "$file" "$tmp"

  if [[ -z "$id" ]]; then
    local derived
    derived=$(derive_id "$tmp/squashfs-root" "$file") \
      || die "cannot determine an app-id, please pass one"
    id=${derived% *} src=${derived##* }
    check_id "$id"
    dir="$AIM_ROOT/$id"
    # The image picks this id, so it must not gain another app's data.
    [[ ! -e "$dir/app" ]] \
      || die "$id (from $src) is already added; use aim.sh update, or pass a different app-id"
    [[ ! -e "$dir" && ! -L "$dir" ]] \
      || die "$id (from $src) has existing data in $dir; to let this AppImage use it, pass the app-id explicitly"
    echo "using app-id $id (from $src)"
  fi

  mkdir -p "$dir"/{config,data,cache,state,runtime,tmp}
  mv "$tmp/squashfs-root" "$dir/app"
  echo "added $id -> $dir/app"
}

cmd_update() {
  local yes=0
  local -a pos=()
  while (($#)); do
    case "$1" in
      --yes) yes=1 ;;
      -*) die "unknown option: $1" ;;
      *) pos+=("$1") ;;
    esac
    shift
  done
  ((${#pos[@]} >= 1 && ${#pos[@]} <= 2)) || die "usage: aim.sh update <file.AppImage> [app-id] [--yes]"
  local file=${pos[0]} id="" src="given" dir
  [[ -f "$file" ]] || die "no such file: $file"
  if ((${#pos[@]} == 2)); then
    id=${pos[1]}
    check_id "$id"
  fi

  local tmp
  tmp=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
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

  # Updating to the same version would replace the rollback copy with a duplicate.
  if diff -rq --no-dereference "$dir/app" "$tmp/squashfs-root" >/dev/null 2>&1; then
    echo "$id is already this version, nothing changed"
    return 0
  fi

  # Compare what both images say they are. A file name proves nothing.
  [[ "$new_ident" != *" file-name" ]] || new_ident=""
  old_ident=$(derive_id "$dir/app" "") || old_ident=""
  new_ident=${new_ident% *} old_ident=${old_ident% *}
  if [[ -z "$new_ident" || -z "$old_ident" ]]; then
    warn "cannot check that this is the same app: no id in the metadata"
  elif [[ "$new_ident" != "$old_ident" ]]; then
    warn "this may be a DIFFERENT app: installed is $old_ident, new file is $new_ident"
  fi

  if ((!yes)); then
    local ans=""
    echo "Update $id ($src) from $file."
    read -r -p "The new version gets access to the app's existing data. Continue? [y/N] " ans || true
    [[ "$ans" == [yY] || "$ans" == [yY][eE][sS] ]] || die "aborted, nothing changed"
  fi

  # Stage on the same filesystem, so that the swap itself is only renames.
  rm -rf -- "$dir/app.new"
  mv -- "$tmp/squashfs-root" "$dir/app.new" \
    || { rm -rf -- "$dir/app.new"; die "could not store the new version, nothing changed"; }
  rm -rf -- "$dir/app.old"
  mv -T -- "$dir/app" "$dir/app.old"
  mv -T -- "$dir/app.new" "$dir/app" \
    || { mv -T -- "$dir/app.old" "$dir/app"; die "update failed, previous version restored"; }
  echo "updated $id (undo with: aim.sh rollback $id)"
}

# Swap binaries with the previous version. Config and data are not touched.
cmd_rollback() {
  local id=${1:-}
  check_id "$id"
  local dir="$AIM_ROOT/$id"
  [[ -d "$dir/app.old" ]] || die "$id has no previous version"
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
}

cmd_list() {
  [[ -d "$AIM_ROOT" ]] || return 0
  local d
  for d in "$AIM_ROOT"/*/; do
    [[ -x "${d}app/AppRun" ]] && basename "$d"
  done
  return 0
}

cmd_remove() {
  local id=${1:-} purge=0
  check_id "$id"
  shift
  [[ "${1:-}" == --purge-data ]] && purge=1
  local dir="$AIM_ROOT/$id"
  [[ -d "$dir" ]] || die "unknown app: $id"
  if ((purge)); then
    read -r -p "Delete ALL data for $id in $dir? Type the app-id to confirm: " ans
    [[ "$ans" == "$id" ]] || die "aborted"
    rm -rf -- "$dir"
    echo "purged $id"
  else
    rm -rf -- "$dir/app" "$dir/app.old" "$dir/app.new"
    echo "removed binaries of $id (data kept in $dir; use --purge-data to delete)"
  fi
}

cmd_run() {
  local id=${1:-} net=0 wayland=1 audio=1 gpu=1 clear=0 dry=0
  check_id "$id"
  shift
  while (($#)); do
    case "$1" in
      --net) net=1 ;;
      --no-wayland) wayland=0 ;;
      --no-audio) audio=0 ;;
      --no-gpu) gpu=0 ;;
      --clear-cache) clear=1 ;;
      --dry-run) dry=1 ;;
      --) shift; break ;;
      *) die "unknown option: $1" ;;
    esac
    shift
  done

  local dir="$AIM_ROOT/$id" uid host_rt
  uid=$(id -u)
  [[ -x "$dir/app/AppRun" ]] || die "$id is not installed (aim.sh add)"
  ((dry)) || command -v bwrap >/dev/null 2>&1 || die "bwrap not found"
  host_rt="${XDG_RUNTIME_DIR:-/run/user/$uid}"

  # Temporary dirs start empty and are wiped on exit.
  wipe_tmp() { rm -rf "$dir/runtime" "$dir/tmp"; }
  wipe_tmp
  mkdir -p "$dir"/{config,data,cache,state,runtime,tmp}
  ((clear)) && { rm -rf "$dir/cache"; mkdir -p "$dir/cache"; }

  local rt="/run/user/$uid"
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

  if ((net)); then
    args+=(--share-net)
    [[ -e /etc/resolv.conf ]] && args+=(--ro-bind /etc/resolv.conf /etc/resolv.conf)
  fi

  if ((wayland)); then
    local wd="${WAYLAND_DISPLAY:-wayland-0}"
    if [[ -S "$host_rt/$wd" ]]; then
      args+=(--ro-bind "$host_rt/$wd" "$rt/$wd" --setenv WAYLAND_DISPLAY "$wd")
    else
      warn "wayland socket $host_rt/$wd not found"
    fi
  fi

  if ((audio)); then
    local found=0
    if [[ -S "$host_rt/pipewire-0" ]]; then
      args+=(--ro-bind "$host_rt/pipewire-0" "$rt/pipewire-0"); found=1
    fi
    if [[ -S "$host_rt/pulse/native" ]]; then
      args+=(--dir "$rt/pulse" --ro-bind "$host_rt/pulse/native" "$rt/pulse/native"
             --setenv PULSE_SERVER "unix:$rt/pulse/native"); found=1
    fi
    ((found)) || warn "no PipeWire/Pulse socket found in $host_rt"
  fi

  if ((gpu)); then
    if [[ -d /dev/dri ]]; then
      args+=(--dev-bind /dev/dri /dev/dri)
      [[ -d /sys/dev/char ]] && args+=(--ro-bind /sys/dev/char /sys/dev/char)
      [[ -d /sys/devices ]] && args+=(--ro-bind /sys/devices /sys/devices)
    else
      warn "/dev/dri not found"
    fi
  fi

  args+=(--chdir "$SANDBOX_HOME" /app/AppRun "$@")

  if ((dry)); then
    printf 'bwrap'
    printf ' %q' "${args[@]}"
    printf '\n'
    wipe_tmp
    return 0
  fi

  # Expand the path now: $dir is local and gone by the time EXIT fires.
  local qdir
  printf -v qdir '%q' "$dir"
  # shellcheck disable=SC2064
  trap "rm -rf -- $qdir/runtime $qdir/tmp" EXIT
  # No exec: the trap must run after the app exits.
  bwrap "${args[@]}"
}

main() {
  local cmd=${1:-}
  shift || true
  case "$cmd" in
    add) cmd_add "$@" ;;
    update) cmd_update "$@" ;;
    rollback) cmd_rollback "$@" ;;
    run) cmd_run "$@" ;;
    list) cmd_list ;;
    remove) cmd_remove "$@" ;;
    -h|--help|help|"") usage ;;
    *) usage >&2; exit 2 ;;
  esac
}

main "$@"
