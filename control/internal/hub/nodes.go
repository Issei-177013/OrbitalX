package hub

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"sync"
	"time"

	"github.com/Issei-177013/OrbitalX/control/internal/executor"
	"github.com/Issei-177013/OrbitalX/control/internal/security"
	"github.com/Issei-177013/OrbitalX/control/proto"
)

var nodeNameRe = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$`)

type NodeRecord struct {
	Name      string `json:"name"`
	TokenHash string `json:"token_hash"`
	CreatedAt int64  `json:"created_at"`
}

type NodeInfo struct {
	Name            string             `json:"name"`
	Online          bool               `json:"online"`
	IsLocal         bool               `json:"is_local"`
	LastSeen        int64              `json:"last_seen,omitempty"`
	OrbitalXVersion string             `json:"orbitalx_version,omitempty"`
	Hostname        string             `json:"hostname,omitempty"`
	ActiveCount     int                `json:"active_count"`
	TotalCount      int                `json:"total_count"`
	System          *proto.SystemStats `json:"system,omitempty"`
}

type nodeSession struct {
	name      string
	stream    proto.NodeControl_ConnectServer
	sendMu    sync.Mutex
	pendMu    sync.Mutex
	pending   map[string]chan *proto.CommandResponse
	lastSeen  int64
	heartbeat *proto.Heartbeat
	cancel    context.CancelFunc
}

func (s *nodeSession) send(p *proto.HubPacket) error {
	s.sendMu.Lock()
	defer s.sendMu.Unlock()
	return s.stream.Send(p)
}

type Manager struct {
	nodesPath   string
	orbitalxBin string

	mu       sync.RWMutex
	records  map[string]NodeRecord
	sessions map[string]*nodeSession
}

func NewManager(nodesPath, orbitalxBin string) (*Manager, error) {
	if orbitalxBin == "" {
		orbitalxBin = executor.DefaultOrbitalXBin
	}
	m := &Manager{
		nodesPath:   nodesPath,
		orbitalxBin: orbitalxBin,
		records:     make(map[string]NodeRecord),
		sessions:    make(map[string]*nodeSession),
	}
	if err := m.reloadLocked(); err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	return m, nil
}

func (m *Manager) reloadLocked() error {
	b, err := os.ReadFile(m.nodesPath)
	if err != nil {
		return err
	}
	var list []NodeRecord
	if err := json.Unmarshal(b, &list); err != nil {
		return err
	}
	next := make(map[string]NodeRecord, len(list))
	for _, r := range list {
		if r.Name != "" {
			next[r.Name] = r
		}
	}
	m.records = next
	return nil
}

func (m *Manager) saveLocked() error {
	list := make([]NodeRecord, 0, len(m.records))
	for _, r := range m.records {
		list = append(list, r)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Name < list[j].Name })
	if err := os.MkdirAll(filepath.Dir(m.nodesPath), 0o750); err != nil {
		return err
	}
	b, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	tmp := m.nodesPath + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, m.nodesPath)
}

func ValidNodeName(name string) bool {
	return name != "local" && nodeNameRe.MatchString(name)
}

func (m *Manager) RegisterNode(name string) (string, error) {
	if !ValidNodeName(name) {
		return "", fmt.Errorf("invalid node name %q (use letters, digits, '-' or '_', not 'local')", name)
	}
	tok, err := security.RandomTokenHex(24)
	if err != nil {
		return "", err
	}

	m.mu.Lock()
	defer m.mu.Unlock()
	_ = m.reloadLocked()
	if _, exists := m.records[name]; exists {
		return "", fmt.Errorf("node %q already exists", name)
	}
	m.records[name] = NodeRecord{
		Name:      name,
		TokenHash: security.HashTokenSHA256(tok),
		CreatedAt: time.Now().Unix(),
	}
	if err := m.saveLocked(); err != nil {
		delete(m.records, name)
		return "", err
	}
	return tok, nil
}

func (m *Manager) RemoveNode(name string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	_ = m.reloadLocked()
	if _, exists := m.records[name]; !exists {
		return fmt.Errorf("node %q not found", name)
	}
	delete(m.records, name)
	if sess, ok := m.sessions[name]; ok {
		if sess.cancel != nil {
			sess.cancel()
		}
		delete(m.sessions, name)
	}
	return m.saveLocked()
}

func (m *Manager) Authenticate(token string) (string, bool) {
	if token == "" {
		return "", false
	}
	hash := security.HashTokenSHA256(token)

	m.mu.Lock()
	defer m.mu.Unlock()
	_ = m.reloadLocked()
	for name, rec := range m.records {
		if security.EqualTokens(rec.TokenHash, hash) {
			return name, true
		}
	}
	return "", false
}

func (m *Manager) attachSession(name string, stream proto.NodeControl_ConnectServer, cancel context.CancelFunc) *nodeSession {
	sess := &nodeSession{
		name:     name,
		stream:   stream,
		pending:  make(map[string]chan *proto.CommandResponse),
		lastSeen: time.Now().Unix(),
		cancel:   cancel,
	}
	m.mu.Lock()
	if old, ok := m.sessions[name]; ok && old.cancel != nil {
		old.cancel()
	}
	m.sessions[name] = sess
	m.mu.Unlock()
	return sess
}

func (m *Manager) detachSession(name string, sess *nodeSession) {
	m.mu.Lock()
	if cur, ok := m.sessions[name]; ok && cur == sess {
		delete(m.sessions, name)
	}
	m.mu.Unlock()

	sess.pendMu.Lock()
	for id, ch := range sess.pending {
		close(ch)
		delete(sess.pending, id)
	}
	sess.pendMu.Unlock()
}

func (m *Manager) updateHeartbeat(name string, sess *nodeSession, hb *proto.Heartbeat) {
	m.mu.Lock()
	if cur, ok := m.sessions[name]; ok && cur == sess {
		sess.lastSeen = time.Now().Unix()
		sess.heartbeat = hb
	}
	m.mu.Unlock()
}

func (m *Manager) deliverResponse(sess *nodeSession, resp *proto.CommandResponse) {
	if resp == nil || resp.RequestID == "" {
		return
	}
	sess.pendMu.Lock()
	ch, ok := sess.pending[resp.RequestID]
	if ok {
		delete(sess.pending, resp.RequestID)
	}
	sess.pendMu.Unlock()
	if ok {
		ch <- resp
	}
}

func newRequestID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func (m *Manager) Execute(ctx context.Context, targetNode string, req *proto.CommandRequest) (*proto.CommandResponse, error) {
	if req == nil {
		return nil, fmt.Errorf("nil request")
	}
	if _, err := executor.ValidateRequest(req); err != nil {
		return nil, err
	}
	if targetNode == "" || targetNode == "local" {
		start := time.Now()
		resp := executor.Run(ctx, m.orbitalxBin, req)
		log.Printf("exec node=local action=%s exit=%d dur=%s", req.Action, resp.ExitCode, time.Since(start).Round(time.Millisecond))
		return resp, nil
	}

	m.mu.RLock()
	sess, ok := m.sessions[targetNode]
	m.mu.RUnlock()
	if !ok {
		return nil, fmt.Errorf("node %q is offline", targetNode)
	}

	reqCopy := *req
	reqCopy.RequestID = newRequestID()
	ch := make(chan *proto.CommandResponse, 1)

	sess.pendMu.Lock()
	sess.pending[reqCopy.RequestID] = ch
	sess.pendMu.Unlock()

	cleanup := func() {
		sess.pendMu.Lock()
		delete(sess.pending, reqCopy.RequestID)
		sess.pendMu.Unlock()
	}

	if err := sess.send(&proto.HubPacket{Exec: &reqCopy}); err != nil {
		cleanup()
		return nil, fmt.Errorf("failed to send command to %q: %w", targetNode, err)
	}

	timeout := time.Duration(reqCopy.TimeoutSec) * time.Second
	if timeout <= 0 {
		timeout = 95 * time.Second
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()

	start := time.Now()
	select {
	case resp, ok := <-ch:
		if !ok || resp == nil {
			return nil, fmt.Errorf("node %q disconnected while running command", targetNode)
		}
		log.Printf("exec node=%s action=%s exit=%d dur=%s", targetNode, reqCopy.Action, resp.ExitCode, time.Since(start).Round(time.Millisecond))
		return resp, nil
	case <-timer.C:
		cleanup()
		return nil, fmt.Errorf("command timed out waiting for node %q", targetNode)
	case <-ctx.Done():
		cleanup()
		return nil, ctx.Err()
	}
}

func (m *Manager) ListNodes(ctx context.Context) []NodeInfo {
	localHB := executor.CollectHeartbeat(ctx, m.orbitalxBin)
	out := []NodeInfo{{
		Name:            "local",
		Online:          true,
		IsLocal:         true,
		LastSeen:        time.Now().Unix(),
		OrbitalXVersion: localHB.OrbitalXVersion,
		Hostname:        localHB.Hostname,
		ActiveCount:     localHB.ActiveCount,
		TotalCount:      localHB.TotalCount,
		System:          localHB.System,
	}}

	m.mu.Lock()
	_ = m.reloadLocked()
	names := make([]string, 0, len(m.records))
	for name := range m.records {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		info := NodeInfo{Name: name}
		if sess, ok := m.sessions[name]; ok {
			info.Online = true
			info.LastSeen = sess.lastSeen
			if sess.heartbeat != nil {
				info.OrbitalXVersion = sess.heartbeat.OrbitalXVersion
				info.Hostname = sess.heartbeat.Hostname
				info.ActiveCount = sess.heartbeat.ActiveCount
				info.TotalCount = sess.heartbeat.TotalCount
				info.System = sess.heartbeat.System
			}
		}
		out = append(out, info)
	}
	m.mu.Unlock()
	return out
}
