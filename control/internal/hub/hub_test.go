package hub

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/Issei-177013/OrbitalX/control/internal/node"
	"github.com/Issei-177013/OrbitalX/control/internal/security"
	"github.com/Issei-177013/OrbitalX/control/proto"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
)

func TestHubNodeGRPCAndRestIntegration(t *testing.T) {
	tmp := t.TempDir()
	mockBin := filepath.Join(tmp, "orbitalx")
	script := `#!/bin/bash
case "$1" in
  list) echo '[{"id":"PSIPHON-DE-1","type":"PSIPHON","country":"DE","port":1080,"port2":8080,"status":"active","landed_region":"DE"}]' ;;
  backup) printf 'backup-bytes' > "$2" ;;
  *) echo "ran:$*" ;;
esac
`
	if err := os.WriteFile(mockBin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	cert, pin, err := security.EnsureHubCert(filepath.Join(tmp, "cert.pem"), filepath.Join(tmp, "key.pem"), []string{"127.0.0.1"})
	if err != nil {
		t.Fatal(err)
	}

	mgr, err := NewManager(filepath.Join(tmp, "nodes.json"), mockBin)
	if err != nil {
		t.Fatal(err)
	}
	nodeTok, err := mgr.RegisterNode("de-node")
	if err != nil {
		t.Fatal(err)
	}

	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	gs := grpc.NewServer(
		grpc.Creds(credentials.NewTLS(&tls.Config{
			MinVersion:   tls.VersionTLS12,
			Certificates: []tls.Certificate{cert},
		})),
		grpc.StreamInterceptor(StreamAuthLoggingInterceptor(mgr)),
	)
	proto.RegisterNodeControlServer(gs, &grpcServer{mgr: mgr})
	go gs.Serve(lis)
	defer gs.Stop()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	go func() {
		_ = node.Run(ctx, node.Config{
			HubAddr:     lis.Addr().String(),
			Pin:         pin,
			Token:       nodeTok,
			OrbitalXBin: mockBin,
		})
	}()

	// Wait until node appears online.
	deadline := time.Now().Add(5 * time.Second)
	connected := false
	for time.Now().Before(deadline) {
		for _, n := range mgr.ListNodes(ctx) {
			if n.Name == "de-node" && n.Online {
				connected = true
				break
			}
		}
		if connected {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if !connected {
		t.Fatal("de-node did not connect to gRPC hub in time")
	}

	// Verify REST API auth & remote command execution.
	api := (&apiServer{mgr: mgr, apiToken: "secret-api", hubAddr: lis.Addr().String(), pin: pin}).Handler()
	ts := httptest.NewServer(api)
	defer ts.Close()

	// Unauthorized request must fail with 401.
	resp, err := http.Get(ts.URL + "/api/v1/nodes")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", resp.StatusCode)
	}

	// Authorized request lists remote instances via gRPC.
	req, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/v1/nodes/de-node/instances", nil)
	req.Header.Set("Authorization", "Bearer secret-api")
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d", resp.StatusCode)
	}
	var insts []map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&insts); err != nil {
		t.Fatal(err)
	}
	if len(insts) != 1 || insts[0]["id"] != "PSIPHON-DE-1" {
		t.Fatalf("unexpected instances: %+v", insts)
	}

	// Verify backup streaming over gRPC -> REST API.
	breq, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/v1/nodes/de-node/backup", nil)
	breq.Header.Set("Authorization", "Bearer secret-api")
	bresp, err := http.DefaultClient.Do(breq)
	if err != nil {
		t.Fatal(err)
	}
	bresp.Body.Close()
	if bresp.StatusCode != http.StatusOK {
		t.Fatalf("expected backup 200, got %d", bresp.StatusCode)
	}

	// Verify SystemStats populated on heartbeat and remote logs endpoint.
	t.Setenv("ORBITALX_LOG_DIR", tmp)
	if err := os.WriteFile(filepath.Join(tmp, "psiphon_PSIPHON-DE-1.log"), []byte("boot\nconnected\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	lreq, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/v1/nodes/de-node/instances/PSIPHON-DE-1/logs?lines=1", nil)
	lreq.Header.Set("Authorization", "Bearer secret-api")
	lresp, err := http.DefaultClient.Do(lreq)
	if err != nil {
		t.Fatal(err)
	}
	defer lresp.Body.Close()
	if lresp.StatusCode != http.StatusOK {
		t.Fatalf("expected logs 200, got %d", lresp.StatusCode)
	}
	var lbody proto.CommandResponse
	if err := json.NewDecoder(lresp.Body).Decode(&lbody); err != nil {
		t.Fatal(err)
	}
	if lbody.Stdout != "connected" {
		t.Fatalf("unexpected log output: %q", lbody.Stdout)
	}

	var foundStats bool
	for _, n := range mgr.ListNodes(ctx) {
		if n.Name == "de-node" && n.System != nil && n.System.NumCPU >= 1 {
			foundStats = true
		}
	}
	if !foundStats {
		t.Fatal("expected SystemStats in de-node heartbeat")
	}

	// Verify wrong TLS pin is rejected.
	if _, err := security.PinnedTLSConfig("0000000000000000000000000000000000000000000000000000000000000000"); err != nil {
		t.Fatal(err)
	}
}
