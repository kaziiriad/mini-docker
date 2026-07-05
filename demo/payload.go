// payload.go — the program that runs INSIDE the container.
// It exists to make isolation visible: hostname, PID, UID, and filesystem
// should all look different from the host's view of the same things.
//
// The container rootfs (set up by scripts/phase1.sh) has only `bin/payload`
// and `etc/hostname` — no /usr. So this binary must own its own /proc mount
// before it can prove PID 1. golang.org/x/sys/unix gives us mount(2) without
// pulling in libmount.
package main

import (
	"fmt"
	"os"
	"os/exec"
	"runtime"

	"golang.org/x/sys/unix"
)

func main() {
	// Mount a fresh procfs over the host's /proc — sees our PID namespace.
	// If it fails (e.g. running outside a real container), keep going so the
	// rest of the diagnostics still print.
	if err := unix.Mount("proc", "/proc", "proc", 0, ""); err != nil {
		fmt.Fprintln(os.Stderr, "[payload] mount /proc:", err)
	}
	host, _ := os.Hostname()
	fmt.Println("=== hello from inside the container ===")
	fmt.Printf("hostname       : %s\n", host)
	fmt.Printf("pid            : %d\n", os.Getpid())
	fmt.Printf("ppid           : %d\n", os.Getppid())
	fmt.Printf("uid / gid      : %d / %d\n", os.Getuid(), os.Getgid())
	fmt.Printf("go runtime     : %s/%s\n", runtime.GOOS, runtime.GOARCH)
	fmt.Printf("working dir    : %s\n", mustWd())

	fmt.Println("\n--- / contents ---")
	showDir("/")

	fmt.Println("\n--- /proc/1/status (if readable) ---")
	if data, err := os.ReadFile("/proc/1/status"); err == nil {
		fmt.Print(string(data))
	} else {
		fmt.Println("(cannot read /proc/1/status:", err, ")")
	}

	fmt.Println("\n--- ifconfig / ip addr (if present) ---")
	if out, err := exec.Command("ip", "addr").CombinedOutput(); err == nil {
		fmt.Print(string(out))
	} else {
		fmt.Println("(ip not available:", err, ")")
	}

	fmt.Println("=== payload exiting ===")
}

func mustWd() string {
	wd, err := os.Getwd()
	if err != nil {
		return "<unknown>"
	}
	return wd
}

func showDir(p string) {
	entries, err := os.ReadDir(p)
	if err != nil {
		fmt.Printf("  (cannot read %s: %v)\n", p, err)
		return
	}
	for _, e := range entries {
		fmt.Printf("  %s\n", e.Name())
	}
}
