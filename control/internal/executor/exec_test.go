package executor

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/Issei-177013/OrbitalX/control/proto"
)

func TestValidateRequest(t *testing.T) {
	valid := []*proto.CommandRequest{
		{Action: "list"},
		{Action: "test", Args: []string{"all"}},
		{Action: "test", Args: []string{"PSIPHON-DE-1"}},
		{Action: "create-psiphon", Args: []string{"de", "ANY"}},
		{Action: "start", Args: []string{"TOR-US-2"}},
		{Action: "set-upstream", Args: []string{"none"}},
		{Action: "set-upstream", Args: []string{"v2ray", "vless://uuid@example.com:443"}},
		{Action: "set-psiphon-config", StdinData: `{"SponsorId":"abc"}`},
		{Action: "backup"},
		{Action: "xray-snippet"},
		{Action: "update"},
		{Action: "update", Args: []string{"--beta"}},
		{Action: "update", Args: []string{"--main"}},
		{Action: "logs", Args: []string{"PSIPHON-DE-1"}},
		{Action: "logs", Args: []string{"TOR-US-1", "25"}},
	}
	for _, r := range valid {
		if _, err := ValidateRequest(r); err != nil {
			t.Fatalf("expected valid %+v, got error: %v", r, err)
		}
	}

	invalid := []*proto.CommandRequest{
		nil,
		{Action: ""},
		{Action: "bash"},
		{Action: "create-psiphon"},
		{Action: "create-psiphon", Args: []string{"DE;rm -rf /"}},
		{Action: "remove", Args: []string{"../etc/passwd"}},
		{Action: "test", Args: []string{"bad target"}},
		{Action: "set-interval", Args: []string{"60;id"}},
		{Action: "set-upstream", Args: []string{"shell", "id"}},
		{Action: "set-psiphon-config", StdinData: "not-json"},
		{Action: "logs", Args: []string{"../etc/passwd"}},
		{Action: "logs", Args: []string{"PSIPHON-DE-1", "9999"}},
		{Action: "update", Args: []string{"--evil"}},
	}
	for _, r := range invalid {
		if _, err := ValidateRequest(r); err == nil {
			t.Fatalf("expected error for invalid request %+v", r)
		}
	}
}

func TestReadInstanceLogs(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("ORBITALX_LOG_DIR", tmp)
	logFile := filepath.Join(tmp, "psiphon_PSIPHON-DE-1.log")
	if err := os.WriteFile(logFile, []byte("line1\nline2\nline3\nline4\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	resp := Run(context.Background(), "", &proto.CommandRequest{
		Action: "logs",
		Args:   []string{"PSIPHON-DE-1", "2"},
	})
	if resp.ExitCode != 0 {
		t.Fatalf("expected exit 0, got %d (%s)", resp.ExitCode, resp.Error)
	}
	if resp.Stdout != "line3\nline4" {
		t.Fatalf("unexpected log tail: %q", resp.Stdout)
	}
}
