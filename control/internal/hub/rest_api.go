package hub

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"

	"github.com/Issei-177013/OrbitalX/control/internal/security"
	"github.com/Issei-177013/OrbitalX/control/proto"
)

type apiServer struct {
	mgr      *Manager
	apiToken string
	hubAddr  string
	pin      string
}

func (a *apiServer) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/v1/health", a.handleHealth)
	mux.HandleFunc("/api/v1/nodes", a.withAuth(a.handleNodes))
	mux.HandleFunc("/api/v1/nodes/", a.withAuth(a.handleNodeSub))
	return mux
}

func (a *apiServer) withAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		auth := r.Header.Get("Authorization")
		tok := strings.TrimSpace(strings.TrimPrefix(auth, "Bearer "))
		if a.apiToken == "" || !security.EqualTokens(tok, a.apiToken) {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "unauthorized"})
			return
		}
		next(w, r)
	}
}

func (a *apiServer) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "pin": a.pin, "hub_addr": a.hubAddr})
}

func (a *apiServer) handleNodes(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		writeJSON(w, http.StatusOK, map[string]any{"nodes": a.mgr.ListNodes(r.Context())})
	case http.MethodPost:
		var body struct {
			Name string `json:"name"`
		}
		if err := decodeJSON(r, &body); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		tok, err := a.mgr.RegisterNode(body.Name)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, map[string]string{
			"name":     body.Name,
			"token":    tok,
			"pin":      a.pin,
			"hub_addr": a.hubAddr,
		})
	default:
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
	}
}

func (a *apiServer) handleNodeSub(w http.ResponseWriter, r *http.Request) {
	rest := strings.TrimPrefix(r.URL.Path, "/api/v1/nodes/")
	parts := strings.Split(strings.Trim(rest, "/"), "/")
	if len(parts) == 0 || parts[0] == "" {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
		return
	}
	nodeName := parts[0]

	if len(parts) == 1 && r.Method == http.MethodDelete {
		if err := a.mgr.RemoveNode(nodeName); err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]bool{"removed": true})
		return
	}

	if len(parts) == 2 && parts[1] == "instances" {
		switch r.Method {
		case http.MethodGet:
			a.forwardExecJSON(w, r, nodeName, &proto.CommandRequest{Action: "list", TimeoutSec: 20})
		case http.MethodPost:
			var body struct {
				Type    string `json:"type"`
				Country string `json:"country"`
			}
			if err := decodeJSON(r, &body); err != nil {
				writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
				return
			}
			action := "create"
			switch strings.ToLower(body.Type) {
			case "tor":
				action = "create-tor"
			case "psiphon":
				action = "create-psiphon"
			}
			a.forwardExecText(w, r, nodeName, &proto.CommandRequest{
				Action:     action,
				Args:       []string{strings.ToUpper(body.Country)},
				TimeoutSec: 120,
			})
		default:
			writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
		}
		return
	}

	if len(parts) == 4 && parts[1] == "instances" && parts[3] == "logs" && r.Method == http.MethodGet {
		lines := r.URL.Query().Get("lines")
		if lines == "" {
			lines = "50"
		}
		a.forwardExecText(w, r, nodeName, &proto.CommandRequest{
			Action:     "logs",
			Args:       []string{parts[2], lines},
			TimeoutSec: 20,
		})
		return
	}

	if len(parts) == 4 && parts[1] == "instances" && r.Method == http.MethodPost {
		id, action := parts[2], parts[3]
		a.forwardExecText(w, r, nodeName, &proto.CommandRequest{
			Action:     action,
			Args:       []string{id},
			TimeoutSec: 60,
		})
		return
	}

	if len(parts) == 2 && parts[1] == "test" && r.Method == http.MethodPost {
		var body struct {
			Target string `json:"target"`
		}
		_ = decodeJSON(r, &body)
		target := body.Target
		if target == "" {
			target = "all"
		}
		a.forwardExecJSON(w, r, nodeName, &proto.CommandRequest{
			Action:     "test",
			Args:       []string{target},
			TimeoutSec: 90,
		})
		return
	}

	if len(parts) == 2 && parts[1] == "xray-snippet" && r.Method == http.MethodGet {
		a.forwardExecJSON(w, r, nodeName, &proto.CommandRequest{Action: "xray-snippet", TimeoutSec: 20})
		return
	}

	if len(parts) == 2 && parts[1] == "upstream" && r.Method == http.MethodPost {
		var body struct {
			Mode  string `json:"mode"`
			Value string `json:"value"`
		}
		if err := decodeJSON(r, &body); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		args := []string{body.Mode}
		if body.Value != "" {
			args = append(args, body.Value)
		}
		a.forwardExecText(w, r, nodeName, &proto.CommandRequest{
			Action:     "set-upstream",
			Args:       args,
			TimeoutSec: 60,
		})
		return
	}

	if len(parts) == 2 && parts[1] == "backup" && r.Method == http.MethodPost {
		resp, err := a.mgr.Execute(r.Context(), nodeName, &proto.CommandRequest{Action: "backup", TimeoutSec: 60})
		if err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
			return
		}
		if resp.ExitCode != 0 || resp.FileB64 == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": firstErr(resp)})
			return
		}
		raw, err := base64.StdEncoding.DecodeString(resp.FileB64)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		w.Header().Set("Content-Type", "application/gzip")
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=%q", resp.FileName))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(raw)
		return
	}

	if len(parts) == 2 && parts[1] == "update" && r.Method == http.MethodPost {
		var body struct {
			Channel string `json:"channel"`
		}
		_ = decodeJSON(r, &body)
		var args []string
		switch strings.ToLower(strings.TrimSpace(body.Channel)) {
		case "beta":
			args = []string{"--beta"}
		case "main", "stable":
			args = []string{"--main"}
		}
		a.forwardExecText(w, r, nodeName, &proto.CommandRequest{Action: "update", Args: args, TimeoutSec: 180})
		return
	}

	writeJSON(w, http.StatusNotFound, map[string]string{"error": "unknown endpoint"})
}

func (a *apiServer) forwardExecJSON(w http.ResponseWriter, r *http.Request, node string, req *proto.CommandRequest) {
	resp, err := a.mgr.Execute(r.Context(), node, req)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	if resp.ExitCode != 0 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": firstErr(resp)})
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(resp.Stdout))
}

func (a *apiServer) forwardExecText(w http.ResponseWriter, r *http.Request, node string, req *proto.CommandRequest) {
	resp, err := a.mgr.Execute(r.Context(), node, req)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
		return
	}
	status := http.StatusOK
	if resp.ExitCode != 0 {
		status = http.StatusBadRequest
	}
	writeJSON(w, status, resp)
}

func decodeJSON(r *http.Request, v any) error {
	defer r.Body.Close()
	body, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	if err != nil {
		return err
	}
	return json.Unmarshal(body, v)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func firstErr(resp *proto.CommandResponse) string {
	if resp.Error != "" {
		return resp.Error
	}
	if resp.Stderr != "" {
		return resp.Stderr
	}
	return resp.Stdout
}
