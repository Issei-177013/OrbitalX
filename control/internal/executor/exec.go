package executor

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/Issei-177013/OrbitalX/control/internal/sysstats"
	"github.com/Issei-177013/OrbitalX/control/proto"
)

const DefaultOrbitalXBin = "/usr/local/bin/orbitalx"
const DefaultLogDir = "/var/log/orbitalx"
const maxBackupSize = 20 << 20

var (
	countryRe    = regexp.MustCompile(`^[A-Z]{2,3}$`)
	instanceIDRe = regexp.MustCompile(`^(TOR|PSIPHON)-[A-Z]{2,3}-[0-9]+$`)
	digitsRe     = regexp.MustCompile(`^[0-9]+$`)
)

// ValidateRequest enforces a strict allowlist of orbitalx CLI actions and
// argument shapes so compromised Hub commands cannot execute arbitrary shell input.
func ValidateRequest(req *proto.CommandRequest) ([]string, error) {
	if req == nil || req.Action == "" {
		return nil, fmt.Errorf("missing action")
	}
	switch req.Action {
	case "list":
		return []string{"list", "--json"}, nil
	case "test":
		target := "all"
		if len(req.Args) > 0 && req.Args[0] != "" {
			if req.Args[0] != "all" && !instanceIDRe.MatchString(req.Args[0]) {
				return nil, fmt.Errorf("invalid test target")
			}
			target = req.Args[0]
		}
		return []string{"test", target, "--json"}, nil
	case "create", "create-tor", "create-psiphon":
		if len(req.Args) == 0 || len(req.Args) > 10 {
			return nil, fmt.Errorf("expected 1..10 country codes")
		}
		args := []string{req.Action}
		for _, c := range req.Args {
			cc := strings.ToUpper(strings.TrimSpace(c))
			if !countryRe.MatchString(cc) {
				return nil, fmt.Errorf("invalid country code %q", c)
			}
			args = append(args, cc)
		}
		return args, nil
	case "start", "stop", "restart", "remove":
		if len(req.Args) != 1 || !instanceIDRe.MatchString(req.Args[0]) {
			return nil, fmt.Errorf("invalid instance id")
		}
		return []string{req.Action, req.Args[0]}, nil
	case "set-interval", "set-autorestart":
		if len(req.Args) != 1 || !digitsRe.MatchString(req.Args[0]) {
			return nil, fmt.Errorf("expected numeric value")
		}
		return []string{req.Action, req.Args[0]}, nil
	case "set-upstream":
		if len(req.Args) < 1 || len(req.Args) > 2 {
			return nil, fmt.Errorf("invalid upstream args")
		}
		mode := req.Args[0]
		switch mode {
		case "none":
			return []string{"set-upstream", "none"}, nil
		case "proxy", "v2ray":
			if len(req.Args) != 2 || strings.TrimSpace(req.Args[1]) == "" {
				return nil, fmt.Errorf("missing upstream value")
			}
			return []string{"set-upstream", mode, req.Args[1]}, nil
		default:
			return nil, fmt.Errorf("invalid upstream mode")
		}
	case "test-upstream":
		if len(req.Args) == 0 {
			return []string{"test-upstream"}, nil
		}
		if len(req.Args) == 2 && (req.Args[0] == "proxy" || req.Args[0] == "v2ray") {
			return []string{"test-upstream", req.Args[0], req.Args[1]}, nil
		}
		return nil, fmt.Errorf("invalid test-upstream args")
	case "xray-snippet", "show-psiphon-config", "update-core":
		return []string{req.Action}, nil
	case "update":
		if len(req.Args) > 0 && req.Args[0] != "" {
			if req.Args[0] != "--beta" && req.Args[0] != "--main" {
				return nil, fmt.Errorf("invalid update flag %q", req.Args[0])
			}
			return []string{"update", req.Args[0]}, nil
		}
		return []string{"update"}, nil
	case "set-psiphon-config":
		if len(req.Args) == 1 && req.Args[0] == "clear" {
			return []string{"set-psiphon-config", "clear"}, nil
		}
		var obj map[string]any
		if json.Unmarshal([]byte(req.StdinData), &obj) != nil {
			return nil, fmt.Errorf("psiphon config must be a JSON object")
		}
		return []string{"set-psiphon-config", "-"}, nil
	case "backup":
		return []string{"backup"}, nil
	case "logs":
		if len(req.Args) < 1 || !instanceIDRe.MatchString(req.Args[0]) {
			return nil, fmt.Errorf("invalid instance id for logs")
		}
		lines := "50"
		if len(req.Args) >= 2 && req.Args[1] != "" {
			n, err := strconv.Atoi(req.Args[1])
			if err != nil || n < 1 || n > 200 {
				return nil, fmt.Errorf("log lines must be between 1 and 200")
			}
			lines = strconv.Itoa(n)
		}
		return []string{"logs", req.Args[0], lines}, nil
	default:
		return nil, fmt.Errorf("action %q is not allowed", req.Action)
	}
}

// Run executes a validated orbitalx CLI command with shell=false.
func Run(ctx context.Context, orbitalxBin string, req *proto.CommandRequest) *proto.CommandResponse {
	if orbitalxBin == "" {
		orbitalxBin = DefaultOrbitalXBin
	}
	resp := &proto.CommandResponse{RequestID: req.RequestID}
	args, err := ValidateRequest(req)
	if err != nil {
		resp.ExitCode = 1
		resp.Error = err.Error()
		return resp
	}

	timeout := time.Duration(req.TimeoutSec) * time.Second
	if timeout <= 0 {
		timeout = 90 * time.Second
	}
	runCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	if req.Action == "logs" {
		n, _ := strconv.Atoi(args[2])
		out, lerr := readInstanceLogs(runCtx, args[1], n)
		resp.Stdout = out
		if lerr != nil {
			resp.ExitCode = 1
			resp.Error = lerr.Error()
		}
		return resp
	}

	var backupTmp string
	if req.Action == "backup" {
		f, err := os.CreateTemp("", "orbitalx-backup-*.tar.gz")
		if err != nil {
			resp.ExitCode = 1
			resp.Error = err.Error()
			return resp
		}
		backupTmp = f.Name()
		f.Close()
		defer os.Remove(backupTmp)
		args = []string{"backup", backupTmp}
	}

	cmd := exec.CommandContext(runCtx, orbitalxBin, args...)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if req.Action == "set-psiphon-config" && len(args) == 2 && args[1] == "-" {
		cmd.Stdin = strings.NewReader(req.StdinData)
	}

	err = cmd.Run()
	resp.Stdout = stdout.String()
	resp.Stderr = stderr.String()
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			resp.ExitCode = ee.ExitCode()
		} else {
			resp.ExitCode = 1
		}
		resp.Error = err.Error()
		return resp
	}

	if backupTmp != "" {
		b, rerr := os.ReadFile(backupTmp)
		if rerr != nil {
			resp.ExitCode = 1
			resp.Error = rerr.Error()
			return resp
		}
		if len(b) > maxBackupSize {
			resp.ExitCode = 1
			resp.Error = "backup archive exceeds size limit"
			return resp
		}
		host, _ := os.Hostname()
		if host == "" {
			host = "node"
		}
		resp.FileName = fmt.Sprintf("orbitalx-backup-%s-%s.tar.gz", host, time.Now().UTC().Format("20060102-150405"))
		resp.FileB64 = base64.StdEncoding.EncodeToString(b)
	}
	return resp
}

type InstanceSummary struct {
	ID          string `json:"id"`
	Type        string `json:"type"`
	Country     string `json:"country"`
	CountryName string `json:"country_name"`
	Port        int    `json:"port"`
	Port2       int    `json:"port2"`
	Status      string `json:"status"`
	ExitIP      string `json:"exit_ip"`
	Landed      string `json:"landed_region"`
}

func CollectHeartbeat(ctx context.Context, orbitalxBin string) *proto.Heartbeat {
	if orbitalxBin == "" {
		orbitalxBin = DefaultOrbitalXBin
	}
	host, _ := os.Hostname()
	ver := "unknown"
	if b, err := os.ReadFile("/usr/local/bin/VERSION"); err == nil {
		ver = strings.TrimSpace(string(b))
	}
	hb := &proto.Heartbeat{
		OrbitalXVersion: ver,
		Hostname:        host,
		System:          sysstats.Collect(),
	}

	res := Run(ctx, orbitalxBin, &proto.CommandRequest{Action: "list", TimeoutSec: 10})
	if res.ExitCode == 0 && strings.TrimSpace(res.Stdout) != "" {
		var list []InstanceSummary
		if json.Unmarshal([]byte(res.Stdout), &list) == nil {
			hb.TotalCount = len(list)
			for _, item := range list {
				if item.Status == "active" {
					hb.ActiveCount++
				}
			}
		}
	}
	return hb
}

func readInstanceLogs(ctx context.Context, instanceID string, lines int) (string, error) {
	if lines <= 0 {
		lines = 50
	}
	logDir := os.Getenv("ORBITALX_LOG_DIR")
	if logDir == "" {
		logDir = DefaultLogDir
	}
	prefix := "psiphon"
	unitPrefix := "orbitalx-psiphon"
	if strings.HasPrefix(instanceID, "TOR-") {
		prefix = "tor"
		unitPrefix = "orbitalx-tor"
	}
	logPath := filepath.Join(logDir, fmt.Sprintf("%s_%s.log", prefix, instanceID))
	if b, err := os.ReadFile(logPath); err == nil {
		all := strings.Split(strings.TrimRight(string(b), "\r\n"), "\n")
		if len(all) > lines {
			all = all[len(all)-lines:]
		}
		return strings.Join(all, "\n"), nil
	}

	out, err := exec.CommandContext(ctx, "journalctl", "-u", fmt.Sprintf("%s-%s", unitPrefix, instanceID), "-n", strconv.Itoa(lines), "--no-pager").CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("log file not found at %s", logPath)
	}
	return strings.TrimSpace(string(out)), nil
}
