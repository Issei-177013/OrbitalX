package hub

import (
	"context"
	"crypto/tls"
	"log"
	"net"
	"net/http"
	"time"

	"github.com/Issei-177013/OrbitalX/control/internal/security"
	"github.com/Issei-177013/OrbitalX/control/proto"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/keepalive"
)

type Config struct {
	GRPCListen  string         `json:"grpc_listen"`
	APIListen   string         `json:"api_listen"`
	PublicHost  string         `json:"public_host"`
	APIToken    string         `json:"api_token"`
	CertPath    string         `json:"cert_path"`
	KeyPath     string         `json:"key_path"`
	NodesPath   string         `json:"nodes_path"`
	OrbitalXBin string         `json:"orbitalx_bin,omitempty"`
	Telegram    TelegramConfig `json:"telegram"`
}

func Run(ctx context.Context, cfg Config) error {
	if cfg.GRPCListen == "" {
		cfg.GRPCListen = "0.0.0.0:24443"
	}
	if cfg.APIListen == "" {
		cfg.APIListen = "127.0.0.1:24480"
	}
	if cfg.CertPath == "" {
		cfg.CertPath = "/etc/orbitalx/hub-cert.pem"
	}
	if cfg.KeyPath == "" {
		cfg.KeyPath = "/etc/orbitalx/hub-key.pem"
	}
	if cfg.NodesPath == "" {
		cfg.NodesPath = "/etc/orbitalx/nodes.json"
	}

	var extraHosts []string
	if cfg.PublicHost != "" {
		extraHosts = append(extraHosts, cfg.PublicHost)
	}
	cert, pin, err := security.EnsureHubCert(cfg.CertPath, cfg.KeyPath, extraHosts)
	if err != nil {
		return err
	}

	mgr, err := NewManager(cfg.NodesPath, cfg.OrbitalXBin)
	if err != nil {
		return err
	}

	tlsCfg := &tls.Config{
		MinVersion:   tls.VersionTLS12,
		Certificates: []tls.Certificate{cert},
	}

	grpcLis, err := net.Listen("tcp", cfg.GRPCListen)
	if err != nil {
		return err
	}
	gs := grpc.NewServer(
		grpc.Creds(credentials.NewTLS(tlsCfg)),
		grpc.StreamInterceptor(StreamAuthLoggingInterceptor(mgr)),
		grpc.KeepaliveParams(keepalive.ServerParameters{
			Time:    25 * time.Second,
			Timeout: 10 * time.Second,
		}),
		grpc.KeepaliveEnforcementPolicy(keepalive.EnforcementPolicy{
			MinTime:             10 * time.Second,
			PermitWithoutStream: true,
		}),
	)
	proto.RegisterNodeControlServer(gs, &grpcServer{mgr: mgr})

	_, port, _ := net.SplitHostPort(cfg.GRPCListen)
	hubAddr := cfg.PublicHost
	if hubAddr == "" {
		hubAddr = cfg.GRPCListen
	} else if port != "" {
		hubAddr = net.JoinHostPort(hubAddr, port)
	}

	apiSrv := &http.Server{
		Addr: cfg.APIListen,
		Handler: (&apiServer{
			mgr:      mgr,
			apiToken: cfg.APIToken,
			hubAddr:  hubAddr,
			pin:      pin,
		}).Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	StartTelegramBot(ctx, cfg.Telegram, mgr)

	errCh := make(chan error, 2)
	go func() {
		log.Printf("gRPC hub listening on %s (pin=%s)", cfg.GRPCListen, pin)
		errCh <- gs.Serve(grpcLis)
	}()
	go func() {
		log.Printf("REST API listening on %s", cfg.APIListen)
		if err := apiSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			errCh <- err
		}
	}()

	select {
	case <-ctx.Done():
		gs.GracefulStop()
		shutCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = apiSrv.Shutdown(shutCtx)
		return nil
	case err := <-errCh:
		gs.Stop()
		_ = apiSrv.Close()
		return err
	}
}
