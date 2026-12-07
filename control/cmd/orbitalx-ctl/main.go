package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"syscall"

	"github.com/Issei-177013/OrbitalX/control/internal/hub"
	"github.com/Issei-177013/OrbitalX/control/internal/node"
)

var Version = "dev"

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage: orbitalx-ctl <hub|node|version> [--config path]")
		os.Exit(2)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	switch os.Args[1] {
	case "version":
		fmt.Println(Version)
	case "hub":
		fs := flag.NewFlagSet("hub", flag.ExitOnError)
		cfgPath := fs.String("config", "/etc/orbitalx/hub.json", "hub config path")
		_ = fs.Parse(os.Args[2:])
		var cfg hub.Config
		if err := loadJSON(*cfgPath, &cfg); err != nil {
			log.Fatalf("load hub config: %v", err)
		}
		if err := hub.Run(ctx, cfg); err != nil {
			log.Fatalf("hub exited: %v", err)
		}
	case "node":
		fs := flag.NewFlagSet("node", flag.ExitOnError)
		cfgPath := fs.String("config", "/etc/orbitalx/node.json", "node config path")
		_ = fs.Parse(os.Args[2:])
		var cfg node.Config
		if err := loadJSON(*cfgPath, &cfg); err != nil {
			log.Fatalf("load node config: %v", err)
		}
		if err := node.Run(ctx, cfg); err != nil && err != context.Canceled {
			log.Fatalf("node exited: %v", err)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown subcommand %q\n", os.Args[1])
		os.Exit(2)
	}
}

func loadJSON(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}
