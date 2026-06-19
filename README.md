# mini-docker

Reimplement the plumbing behind Docker using only Linux primitives — no runc, no
containerd, no OCI runtime. The goal: understand exactly what happens between
`docker run` and the kernel.

## Phase status

| Phase | Topic | Status |
|-------|-------|--------|
| 1 | Process & FS isolation (`unshare`, `pivot_root`) | in progress |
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
  rootfs/                  # hand-crafted lower layer (image)
  scripts/phase1.sh        # Phase 1 isolation script
  tests/                   # smoke tests (added in Phase 7)
  mini-docker              # Phase 6 orchestrator entrypoint
```

## Phase 1 — what it does

1. Builds a minimal rootfs containing only `bin/payload` and `etc/hostname`.
2. Writes the values into a `.env` file that survives `unshare --user`'s env sanitization.
3. Calls `unshare --user --map-root-user --mount --pid --fork --uts --ipc` so
   the child runs in fresh namespaces.
4. Inside the new namespaces, `pivot_root` swaps `/` to our rootfs, mounts a
   fresh `/proc`, sets the hostname, then `exec`s the static payload.
5. The payload prints its PID (1), hostname, UID, and `/` contents — proving
   the isolation worked.

## Build the payload

```bash
cd demo
CGO_ENABLED=0 GOOS=linux go build -ldflags='-s -w' -o payload payload.go
```

## Run Phase 1

```bash
bash scripts/phase1.sh
```

## Constraints

* Only coreutils, iproute2, and bash are used in the runtime.
* No Go or Python code in the runtime path — only the payload binary.
* Must work inside an unprivileged Docker-in-Docker (the project ships with a
  `--user --map-root-user` workaround).

## Course context

This is project #8 ("Mini docker in Bash") from the AWS DevOps project-ideas
roadmap, Milestone 1 (Linux, Scripting & Containerization).
