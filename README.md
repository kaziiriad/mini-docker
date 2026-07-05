# mini-docker

Reimplement the plumbing behind Docker using only Linux primitives — no runc, no
containerd, no OCI runtime. The goal: understand exactly what happens between
`docker run` and the kernel.

## Phase status

| Phase | Topic | Status |
|-------|-------|--------|
| 1 | Process & FS isolation (`unshare`, `pivot_root`) | done |
| 2 | Static payload binary | done |
| 3 | Overlayfs root filesystem | not started |
| 4 | Cgroups v2 resource limits | not started |
| 5 | Network namespace + veth pair | not started |
| 6 | Orchestrator (`mini-docker run`) | not started |
| 7 | Tests & docs | not started |

## Layout

```
mini-docker/
  demo/payload.go          # static-Go program that runs INSIDE the container
  demo/go.mod              # module: demo, dep: golang.org/x/sys (for mount(2))
  rootfs/                  # hand-crafted lower layer (image) — Phase 3
  scripts/phase1.sh        # Phase 1 isolation script
  tests/                   # smoke tests (added in Phase 7)
  mini-docker              # Phase 6 orchestrator entrypoint
```

## Phase 1 — what it does

Phase 1 gives you a shell-less, libc-less container that proves its own
isolation. The script (`scripts/phase1.sh`) does, in order:

### 1. Real-root probe with fallback

```
UNSHARE_BASE=( --mount --pid --fork --uts --ipc )
if unshare "${UNSHARE_BASE[@]}" true 2>/dev/null; then
    UNSHARE_OPTS=( "${UNSHARE_BASE[@]}" )         # real root available
else
    UNSHARE_OPTS=( --user --map-root-user "${UNSHARE_BASE[@]}" )  # fallback
fi
```

If the kernel accepts `unshare --mount --pid --fork --uts --ipc` directly
(e.g. the script is run on the host as a real-root user, or inside a
`--privileged` container), Phase 1 uses real isolation. Otherwise it falls
back to `--user --map-root-user`, which remaps the container's root to the
host's UID for the duration of the namespaces. In an unprivileged
Docker-in-Docker, the fallback is the path you'll actually hit.

### 2. New namespaces

`unshare` creates:

- **`--mount`** — the script gets its own mount namespace and can mount
  tmpfs / pivot_root without touching the host.
- **`--pid --fork`** — a new PID namespace; the container's first process is
  PID 1. `--fork` is required because a process can't `unshare` its own PID
  namespace.
- **`--uts`** — separate hostname (`ct-demo1` by default).
- **`--ipc`** — separate SysV IPC and POSIX message queues.

### 3. tmpfs + `pivot_root`

```
mount --make-rprivate /        # pivot_root requires a private /
mkdir -p "$ROOTFS"
mount -t tmpfs tmpfs "$ROOTFS"
mkdir -p "$ROOTFS/bin" "$ROOTFS/etc" "$ROOTFS/oldroot" "$ROOTFS/proc"
cp payload  $ROOTFS/bin/payload
echo ct-demo1 > $ROOTFS/etc/hostname
hostname ct-demo1
cd "$ROOTFS"
pivot_root . "$ROOTFS/oldroot"
```

`pivot_root(2)` swaps the root of the mount tree. After the call:
- `/` inside the container **is** the tmpfs that holds the payload.
- The host's previous root is parked at `/oldroot` inside the container.
- `/usr`, `/bin`, `/lib` are gone from the container's view — by design.
  That's why every binary-using step (`mount`, `hostname`) must happen
  **before** `pivot_root`.

### 4. `/proc` is owned by the payload

There's no `mount(8)` in the new rootfs and no libc to link against. So
`demo/payload.go` calls `unix.Mount("proc", "/proc", "proc", 0, "")` itself
at startup, with a `golang.org/x/sys/unix` dependency. The Go payload is
statically linked, so it doesn't need anything from the (now absent) `/usr`.

If `/proc` mount fails (e.g. running outside a real container), the payload
prints the error and continues — the rest of the diagnostics still run.

### 5. Cleanup on exit

- **Inner trap** (inside the namespace): `umount /proc`, `umount /oldroot`,
  lazy umount as a fallback. Without this, the namespace would leak mounts
  back to the parent.
- **Outer trap** (host script): `rm -rf /tmp/md-demo` on `EXIT INT TERM`.
  The `rm -rf` is run unconditionally because `rm` already no-ops on
  missing paths, so there's no TOCTOU pre-check.

## Build the payload

```bash
cd demo
go mod tidy                     # pulls golang.org/x/sys
CGO_ENABLED=0 GOOS=linux go build -ldflags='-s -w' -o payload payload.go
```

The resulting binary is ~1.8 MB, statically linked, and contains the Go
runtime. It runs identically on the host and inside the container.

## Run Phase 1

```bash
bash scripts/phase1.sh
```

Expected output (sanity checks):

```
[phase1] running with --user --map-root-user fallback
[phase1] I am PID 1 in an isolated namespace
=== hello from inside the container ===
hostname       : ct-demo1
pid            : 1
ppid           : 0
uid / gid      : 0 / 0
go runtime     : linux/amd64
working dir    : /

--- / contents ---
  bin
  etc
  oldroot
  proc

--- /proc/1/status (if readable) ---
Name:   payload
Pid:    1
PPid:   0
NStgid: 1
NSpid:  1
...
```

What each line proves:

| Line | Proves |
|------|--------|
| `pid: 1, ppid: 0` | PID namespace — the payload really is the container's init. |
| `uid/gid: 0/0`    | Either real root inside the new userns, or `--map-root-user`. |
| `hostname: ct-demo1` | UTS namespace. |
| `/` has only `bin etc oldroot proc` | pivot_root worked — host's `/usr` etc. are absent. |
| `/proc/1/status` shows `NStgid: 1` | A fresh procfs is mounted on our PID namespace. |

Re-running is safe: the outer script wipes `/tmp/md-demo` on entry and the
inner trap tears the namespace down on exit. No leftover mounts between
runs.

## Troubleshooting

- **"must be superuser to use mount"** during `unshare` — you're in a
  sandbox that blocks even unprivileged mounts. Try the script on a host
  with CAP_SYS_ADMIN or inside a `--privileged` container.
- **`pivot_root: Device or resource busy`** — `/` wasn't made private
  before the call. The script does `mount --make-rprivate /` first; if you
  edited that out, put it back.
- **Empty `/` listing inside the container** — usually means `pivot_root`
  silently fell back to bind-mount semantics. Check that `mount -t tmpfs
  tmpfs "$ROOTFS"` ran without error.
- **`bash: /bin/payload: not found`** — the payload binary wasn't copied
  into `$ROOTFS/bin/` before `pivot_root`. Re-run the build step.

## Constraints

* Only coreutils, iproute2, and bash are used in the runtime.
* No Go or Python code in the runtime path — only the payload binary.
* Must work inside an unprivileged Docker-in-Docker (the project ships with
  a `--user --map-root-user` workaround that's tried first, then selected
  only if a real-root probe fails).

## Course context

This is project #8 ("Mini docker in Bash") from the AWS DevOps project-ideas
roadmap, Milestone 1 (Linux, Scripting & Containerization).