#!/usr/bin/env bash
# scripts/phase1.sh — minimal process & FS isolation (Phase 1).
#
# What this exercises, top to bottom:
#   1. Real-root probe: try `unshare --mount --pid --fork --uts --ipc` directly.
#      If the kernel refuses (e.g. unprivileged container without CAP_SYS_ADMIN),
#      fall back to `--user --map-root-user` so we still work in DinD.
#   2. pivot_root: enter the namespaces, mount a private tmpfs as the new root,
#      populate it with the payload + /etc/hostname, then pivot_root into it.
#      The host's previous root is moved under /oldroot inside the container.
#   3. New PID / UTS / IPC namespaces → PID 1, custom hostname, no host IPC.
#
# NOT yet (later phases): overlayfs, cgroups, networking, no Go orchestrator.

set -euo pipefail

ID="demo1"
ROOT="/tmp/md-demo"
ROOTFS="$ROOT/rootfs"
PAYLOAD_SRC="$(dirname "$0")/../demo/payload"
HOSTNAME="ct-$ID"

# ---------------------------------------------------------------- outer setup
rm -rf "$ROOT"
mkdir -p "$ROOT"

# End-of-run cleanup of the scratch dir. Fires whether the script exits 0
# or non-zero. `rm -rf` already no-ops on missing paths, so no pre-check.
cleanup_root() {
    set +e
    rm -rf "$ROOT"
}
trap cleanup_root EXIT INT TERM

# ------------------------------------------------------------ unshare probing
UNSHARE_BASE=( --mount --pid --fork --uts --ipc )
if unshare "${UNSHARE_BASE[@]}" true 2>/dev/null; then
    UNSHARE_OPTS=( "${UNSHARE_BASE[@]}" )
    echo "[phase1] running with real root isolation"
else
    UNSHARE_OPTS=( --user --map-root-user "${UNSHARE_BASE[@]}" )
    echo "[phase1] running with --user --map-root-user fallback"
fi

# ------------------------------------------------------------------ unshare
unshare "${UNSHARE_OPTS[@]}" /bin/bash -s -- "$ROOT" "$ROOTFS" "$PAYLOAD_SRC" "$HOSTNAME" <<'INNER'
set -euo pipefail
ROOT="$1"
ROOTFS="$2"
PAYLOAD_SRC="$3"
HOSTNAME="$4"

# pivot_root requires / to be a private mount.
mount --make-rprivate /

# Make ROOTFS exist and mount a tmpfs on it as the new root.
mkdir -p "$ROOTFS"
mount -t tmpfs tmpfs "$ROOTFS"

# Populate the (now tmpfs) rootfs. `cp` resolves $PAYLOAD_SRC from the host
# FS view — we haven't pivot_rooted yet, so /usr etc. are still the host's.
mkdir -p "$ROOTFS/bin" "$ROOTFS/etc" "$ROOTFS/oldroot" "$ROOTFS/proc"
cp "$PAYLOAD_SRC" "$ROOTFS/bin/payload"
chmod +x "$ROOTFS/bin/payload"
echo "$HOSTNAME" > "$ROOTFS/etc/hostname"

# All binary-requiring setup must happen BEFORE pivot_root: after pivot,
# /usr is gone from the new root, so /usr/bin/{mount,hostname} aren't on PATH.
hostname "$HOSTNAME"

cd "$ROOTFS"
pivot_root . "$ROOTFS/oldroot"

# Now "/" IS our rootfs. The host's root is parked at /oldroot.
# /proc is mounted by the payload itself (it's a static Go binary and can
# call mount(2) directly).

cleanup() {
    set +e
    umount /proc        2>/dev/null
    umount /oldroot     2>/dev/null
    umount -l /oldroot  2>/dev/null   # lazy umount if busy
}
trap cleanup EXIT INT TERM

echo "[phase1] I am PID $$ in an isolated namespace"
exec /bin/payload
INNER
