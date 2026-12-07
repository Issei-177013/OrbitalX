package sysstats

import (
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Issei-177013/OrbitalX/control/proto"
)

var (
	cpuMu       sync.Mutex
	prevIdle    uint64
	prevTotal   uint64
	hasPrevCPU  bool
)

// Collect reads lightweight host metrics from /proc on Linux without spawning subprocesses.
func Collect() *proto.SystemStats {
	s := &proto.SystemStats{NumCPU: runtime.NumCPU()}

	if total, used, ok := readMemInfo(); ok {
		s.MemTotalMB = total
		s.MemUsedMB = used
	}
	if load, ok := readLoad1(); ok {
		s.Load1 = load
	}
	if up, ok := readUptime(); ok {
		s.UptimeSec = up
	}
	if pct, ok := readCPUPercent(); ok {
		s.CPUPercent = pct
	}
	return s
}

func readMemInfo() (totalMB, usedMB uint64, ok bool) {
	b, err := os.ReadFile("/proc/meminfo")
	if err != nil {
		return 0, 0, false
	}
	var totalKB, availKB uint64
	var hasTotal, hasAvail bool
	for _, line := range strings.Split(string(b), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		v, err := strconv.ParseUint(fields[1], 10, 64)
		if err != nil {
			continue
		}
		switch fields[0] {
		case "MemTotal:":
			totalKB = v
			hasTotal = true
		case "MemAvailable:":
			availKB = v
			hasAvail = true
		}
		if hasTotal && hasAvail {
			break
		}
	}
	if !hasTotal || totalKB == 0 {
		return 0, 0, false
	}
	usedKB := totalKB
	if hasAvail && availKB <= totalKB {
		usedKB = totalKB - availKB
	}
	return totalKB / 1024, usedKB / 1024, true
}

func readLoad1() (float64, bool) {
	b, err := os.ReadFile("/proc/loadavg")
	if err != nil {
		return 0, false
	}
	fields := strings.Fields(string(b))
	if len(fields) < 1 {
		return 0, false
	}
	v, err := strconv.ParseFloat(fields[0], 64)
	return v, err == nil
}

func readUptime() (uint64, bool) {
	b, err := os.ReadFile("/proc/uptime")
	if err != nil {
		return 0, false
	}
	fields := strings.Fields(string(b))
	if len(fields) < 1 {
		return 0, false
	}
	v, err := strconv.ParseFloat(fields[0], 64)
	if err != nil || v < 0 {
		return 0, false
	}
	return uint64(v), true
}

func readCPUSample() (idle, total uint64, ok bool) {
	b, err := os.ReadFile("/proc/stat")
	if err != nil {
		return 0, 0, false
	}
	for _, line := range strings.Split(string(b), "\n") {
		if !strings.HasPrefix(line, "cpu ") {
			continue
		}
		fields := strings.Fields(line)[1:]
		if len(fields) < 4 {
			return 0, 0, false
		}
		for i, f := range fields {
			v, err := strconv.ParseUint(f, 10, 64)
			if err != nil {
				return 0, 0, false
			}
			total += v
			if i == 3 || i == 4 { // idle + iowait
				idle += v
			}
		}
		return idle, total, true
	}
	return 0, 0, false
}

func readCPUPercent() (float64, bool) {
	idle, total, ok := readCPUSample()
	if !ok {
		return 0, false
	}

	cpuMu.Lock()
	defer cpuMu.Unlock()

	if !hasPrevCPU {
		prevIdle, prevTotal, hasPrevCPU = idle, total, true
		cpuMu.Unlock()
		time.Sleep(150 * time.Millisecond)
		idle2, total2, ok2 := readCPUSample()
		cpuMu.Lock()
		if !ok2 || total2 <= total {
			return 0, false
		}
		prevIdle, prevTotal = idle2, total2
		dTotal := float64(total2 - total)
		dIdle := float64(idle2 - idle)
		return round1(100.0 * (dTotal - dIdle) / dTotal), true
	}

	if total <= prevTotal {
		return 0, false
	}
	dTotal := float64(total - prevTotal)
	dIdle := float64(idle - prevIdle)
	prevIdle, prevTotal = idle, total
	return round1(100.0 * (dTotal - dIdle) / dTotal), true
}

func round1(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 100 {
		return 100
	}
	return float64(int(v*10+0.5)) / 10
}
