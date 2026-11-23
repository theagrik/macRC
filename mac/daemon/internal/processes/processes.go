package processes

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"syscall"
)

type Process struct {
	PID    int     `json:"pid"`
	Name   string  `json:"name"`
	CPU    float64 `json:"cpu_percent"`
	Memory float64 `json:"memory_mb"`
	User   string  `json:"user"`
	UID    int     `json:"-"`
}

func List(ctx context.Context, order, search string) ([]Process, error) {
	b, e := exec.CommandContext(ctx, "/bin/ps", "-axo", "pid=,uid=,user=,%cpu=,rss=,comm=").Output()
	if e != nil {
		return nil, e
	}
	p := Parse(string(b))
	q := strings.ToLower(search)
	r := []Process{}
	for _, v := range p {
		if q == "" || strings.Contains(strings.ToLower(v.Name+" "+v.User+" "+strconv.Itoa(v.PID)), q) {
			r = append(r, v)
		}
	}
	sort.SliceStable(r, func(i, j int) bool {
		if order == "memory" {
			return r[i].Memory > r[j].Memory
		}
		return r[i].CPU > r[j].CPU
	})
	return r, nil
}
func Parse(s string) []Process {
	r := []Process{}
	for _, line := range strings.Split(s, "\n") {
		f := strings.Fields(line)
		if len(f) < 6 {
			continue
		}
		pid, e := strconv.Atoi(f[0])
		if e != nil {
			continue
		}
		uid, _ := strconv.Atoi(f[1])
		cpu, _ := strconv.ParseFloat(f[3], 64)
		mem, _ := strconv.ParseFloat(f[4], 64)
		r = append(r, Process{pid, strings.Join(f[5:], " "), cpu, mem / 1024, f[2], uid})
	}
	return r
}
func Kill(ctx context.Context, pid int, force bool) error {
	if pid <= 1 || pid == os.Getpid() || pid == os.Getppid() {
		return errors.New("protected process")
	}
	all, e := List(ctx, "cpu", "")
	if e != nil {
		return e
	}
	for _, p := range all {
		if p.PID == pid {
			if e := canTerminate(p, os.Getuid(), os.Getpid(), os.Getppid()); e != nil {
				return e
			}
			sig := syscall.SIGTERM
			if force {
				sig = syscall.SIGKILL
			}
			return syscall.Kill(pid, sig)
		}
	}
	return errors.New("process no longer exists")
}

func canTerminate(p Process, uid, self, parent int) error {
	if p.PID <= 1 || p.PID == self || p.PID == parent {
		return errors.New("protected process")
	}
	if p.UID != uid {
		return errors.New("only your own processes can be terminated")
	}
	if strings.Contains(p.Name, "macRCMenu") || strings.Contains(p.Name, "macrcd") {
		return errors.New("protected host process")
	}
	return nil
}
