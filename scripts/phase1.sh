#!/usr/bin/env bash
# scripts/phase1.sh — minimal process & FS isolation (Phase 1).
# No overlayfs, no cgroups, no network yet.

set -euo pipefail
ID="demo1"
ROOT="/tmp/md-demo"
ROOTFS="$ROOT/rootfs"
PAYLOAD_SRC="$(dirname "$0")/../demo/payload"
HOSTNAME="ct-$ID"
ENVFILE="$ROOT/.env"


rm -rf "$ROOT"
mkdir -p "$ROOTFS/bin" "$ROOTFS/etc" "$ROOTFS/proc"
cp "$PAYLOAD_SRC" "$ROOTFS/bin/payload"
echo "$HOSTNAME" > "$ROOTFS/etc/hostname"
chmod +x "$ROOTFS/bin/payload"

# outer script writes:
cat > "$ENVFILE" <<EOF
ROOTFS=$ROOTFS
HOSTNAME=$HOSTNAME

EOF

unshare --user --map-root-user --mount --pid --fork --uts --ipc \
    bash -c '
    set -euo pipefail
    source "$1"
    mount --bind "$ROOTFS" /
    mount -t proc proc /proc
    hostname "$HOSTNAME"
    echo "[phase1] I am PID $$ in an isolated namespace"
    exec /bin/payload
    ' bash "$ENVFILE"