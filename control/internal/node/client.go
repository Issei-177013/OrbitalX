package node

import (
	"context"
	"fmt"
	"io"
	"log"
	"sync"
	"time"

	"github.com/Issei-177013/OrbitalX/control/internal/executor"
	"github.com/Issei-177013/OrbitalX/control/internal/security"
	"github.com/Issei-177013/OrbitalX/control/proto"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/keepalive"
	"google.golang.org/grpc/metadata"
)

type Config struct {
	HubAddr     string `json:"hub_addr"`
	Pin         string `json:"pin"`
	Token       string `json:"token"`
	OrbitalXBin string `json:"orbitalx_bin,omitempty"`
}

// Run connects to the Hub over TLS-pinned gRPC and maintains a persistent
// bidirectional control stream with exponential backoff reconnects.
func Run(ctx context.Context, cfg Config) error {
	if cfg.HubAddr == "" || cfg.Pin == "" || cfg.Token == "" {
		return fmt.Errorf("hub_addr, pin, and token are required")
	}
	backoff := 2 * time.Second
	for {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		start := time.Now()
		err := connectOnce(ctx, cfg)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if time.Since(start) > 30*time.Second {
			backoff = 2 * time.Second
		}
		log.Printf("hub connection ended (%v); reconnecting in %s", err, backoff)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(backoff):
		}
		backoff *= 2
		if backoff > 30*time.Second {
			backoff = 30 * time.Second
		}
	}
}

func connectOnce(ctx context.Context, cfg Config) error {
	pinned, err := security.PinnedTLSConfig(cfg.Pin)
	if err != nil {
		return err
	}
	conn, err := grpc.NewClient(
		cfg.HubAddr,
		grpc.WithTransportCredentials(credentials.NewTLS(pinned)),
		grpc.WithDefaultCallOptions(grpc.CallContentSubtype(proto.CodecName)),
		grpc.WithKeepaliveParams(keepalive.ClientParameters{
			Time:                20 * time.Second,
			Timeout:             10 * time.Second,
			PermitWithoutStream: true,
		}),
	)
	if err != nil {
		return err
	}
	defer conn.Close()

	client := proto.NewNodeControlClient(conn)
	mdCtx := metadata.NewOutgoingContext(ctx, metadata.Pairs("authorization", "Bearer "+cfg.Token))
	stream, err := client.Connect(mdCtx)
	if err != nil {
		return err
	}
	log.Printf("connected to hub %s", cfg.HubAddr)

	var sendMu sync.Mutex
	safeSend := func(p *proto.NodePacket) error {
		sendMu.Lock()
		defer sendMu.Unlock()
		return stream.Send(p)
	}

	if err := safeSend(&proto.NodePacket{
		Heartbeat: executor.CollectHeartbeat(ctx, cfg.OrbitalXBin),
	}); err != nil {
		return err
	}

	hbDone := make(chan struct{})
	defer close(hbDone)
	go func() {
		ticker := time.NewTicker(20 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-hbDone:
				return
			case <-ticker.C:
				hb := executor.CollectHeartbeat(ctx, cfg.OrbitalXBin)
				if err := safeSend(&proto.NodePacket{Heartbeat: hb}); err != nil {
					return
				}
			}
		}
	}()

	for {
		pkt, err := stream.Recv()
		if err == io.EOF {
			return fmt.Errorf("stream closed by hub")
		}
		if err != nil {
			return err
		}
		if pkt.Exec != nil {
			req := pkt.Exec
			go func() {
				res := executor.Run(ctx, cfg.OrbitalXBin, req)
				if serr := safeSend(&proto.NodePacket{Response: res}); serr != nil {
					log.Printf("send response %s failed: %v", req.RequestID, serr)
				}
			}()
		}
	}
}
