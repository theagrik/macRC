package sys

import (
	"context"
	"encoding/json"
	"macrc/internal/processes"
	"net"
	"os"
	"os/exec"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

type Interface struct {
	Name      string `json:"name"`
	IP        string `json:"ip"`
	MAC       string `json:"mac"`
	Broadcast string `json:"broadcast"`
}
type Network struct {
	Hostname   string      `json:"hostname"`
	Interfaces []Interface `json:"interfaces"`
}

func Interfaces() Network {
	host, _ := os.Hostname()
	r := Network{host, []Interface{}}
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		if i.Flags&net.FlagUp == 0 || i.Flags&net.FlagLoopback != 0 {
			continue
		}
		as, _ := i.Addrs()
		for _, a := range as {
			ip, n, e := net.ParseCIDR(a.String())
			if e != nil || ip.To4() == nil {
				continue
			}
			v := ip.To4()
			mask := n.Mask
			bc := make(net.IP, 4)
			for k := 0; k < 4; k++ {
				bc[k] = v[k] | ^mask[k]
			}
			r.Interfaces = append(r.Interfaces, Interface{i.Name, ip.String(), i.HardwareAddr.String(), bc.String()})
		}
	}
	return r
}
func output(ctx context.Context, path string, args ...string) string {
	b, _ := exec.CommandContext(ctx, path, args...).Output()
	return string(b)
}
func number(s string) float64 { v, _ := strconv.ParseFloat(strings.TrimSpace(s), 64); return v }

var bat = regexp.MustCompile(`(?m)^[ \t]*-InternalBattery[^\r\n]*?[ \t](\d{1,3})%;([^\r\n]*)`)
var boot = regexp.MustCompile(`sec = (\d+)`)
var pages = regexp.MustCompile(`page size of (\d+) bytes`)
var vm = regexp.MustCompile(`(?m)^([^:\r\n]+):[ \t]+(\d+)\.\r?$`)

func memoryUsedBytes(stats string) (float64, bool) {
	header := pages.FindStringSubmatch(stats)
	if header == nil {
		return 0, false
	}
	pageSize := number(header[1])
	if pageSize <= 0 {
		return 0, false
	}
	counts := map[string]float64{}
	for _, field := range vm.FindAllStringSubmatch(stats, -1) {
		counts[field[1]] = number(field[2])
	}
	anonymous, hasAnonymous := counts["Anonymous pages"]
	purgeable, hasPurgeable := counts["Pages purgeable"]
	wired, hasWired := counts["Pages wired down"]
	compressed, hasCompressed := counts["Pages occupied by compressor"]
	if !hasAnonymous || !hasPurgeable || !hasWired || !hasCompressed {
		return 0, false
	}
	// Active and inactive pages include file cache. Use anonymous, non-purgeable
	// pages plus wired RAM and the compressor's actual resident footprint.
	return (max(0, anonymous-purgeable) + wired + compressed) * pageSize, true
}

func batteryStatus(report string) (percent *float64, status string) {
	header, _, _ := strings.Cut(report, "\n")
	detail := ""
	if m := bat.FindStringSubmatch(report); m != nil {
		if value := number(m[1]); value <= 100 {
			percent = &value
		}
		detail = strings.ToLower(strings.TrimSpace(m[2]))
	}

	switch strings.TrimSpace(header) {
	case "Now drawing from 'Battery Power'":
		return percent, "On Battery"
	case "Now drawing from 'AC Power'":
		phase, _, _ := strings.Cut(detail, ";")
		switch {
		case strings.Contains(detail, "not charging"):
			return percent, "Plugged In (Not Charging)"
		case phase == "charging":
			return percent, "Charging"
		case phase == "charged":
			return percent, "AC Charged"
		default:
			return percent, "Plugged In"
		}
	default:
		return percent, "Unknown"
	}
}

func Snapshot(ctx context.Context) map[string]any {
	r := map[string]any{"network": Interfaces(), "battery_percent": nil, "charging": "Unknown", "thermal": "unknown", "cpu_percent": nil, "memory_used_gb": nil, "memory_total_gb": nil, "uptime_seconds": nil, "top_processes": []processes.Process{}}
	percent, status := batteryStatus(output(ctx, "/usr/bin/pmset", "-g", "batt"))
	if percent != nil {
		r["battery_percent"] = *percent
	}
	r["charging"] = status
	total := number(output(ctx, "/usr/sbin/sysctl", "-n", "hw.memsize"))
	if total > 0 {
		r["memory_total_gb"] = total / (1 << 30)
		if used, ok := memoryUsedBytes(output(ctx, "/usr/bin/vm_stat")); ok && used <= total {
			r["memory_used_gb"] = used / (1 << 30)
		}
	}
	if m := boot.FindStringSubmatch(output(ctx, "/usr/sbin/sysctl", "-n", "kern.boottime")); len(m) > 0 {
		r["uptime_seconds"] = time.Now().Unix() - int64(number(m[1]))
	}

	if value := cpuPercent(); value != nil {
		r["cpu_percent"] = *value
	}
	if p, e := processes.List(ctx, "cpu", ""); e == nil {
		n := min(3, len(p))
		r["top_processes"] = append([]processes.Process{}, p[:n]...)
		sort.SliceStable(p, func(i, j int) bool { return p[i].Memory > p[j].Memory })
		r["top_memory_processes"] = p[:n]
	}

	return r
}
func CopyMap(v any) map[string]any {
	b, _ := json.Marshal(v)
	r := map[string]any{}
	json.Unmarshal(b, &r)
	return r
}
