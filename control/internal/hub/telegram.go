package hub

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"html"
	"io"
	"log"
	"mime/multipart"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/Issei-177013/OrbitalX/control/internal/executor"
	"github.com/Issei-177013/OrbitalX/control/proto"
)

type TelegramConfig struct {
	Enabled  bool    `json:"enabled"`
	Token    string  `json:"token"`
	AdminIDs []int64 `json:"admin_ids"`
}

type tgBot struct {
	cfg    TelegramConfig
	mgr    *Manager
	admins map[int64]bool
	client *http.Client
}

type tgUpdate struct {
	UpdateID int64       `json:"update_id"`
	Message  *tgMessage  `json:"message"`
	Callback *tgCallback `json:"callback_query"`
}

type tgMessage struct {
	MessageID int64   `json:"message_id"`
	Chat      tgChat  `json:"chat"`
	From      *tgUser `json:"from"`
	Text      string  `json:"text"`
}

type tgCallback struct {
	ID      string     `json:"id"`
	From    *tgUser    `json:"from"`
	Message *tgMessage `json:"message"`
	Data    string     `json:"data"`
}

type tgChat struct {
	ID   int64  `json:"id"`
	Type string `json:"type"`
}

type tgUser struct {
	ID int64 `json:"id"`
}

type tgButton struct {
	Text         string `json:"text"`
	CallbackData string `json:"callback_data"`
}

var popularCountries = []string{"ANY", "DE", "NL", "US", "GB", "FR", "FI", "CA", "TR", "JP", "SG", "SE"}

func StartTelegramBot(ctx context.Context, cfg TelegramConfig, mgr *Manager) {
	if !cfg.Enabled || strings.TrimSpace(cfg.Token) == "" {
		return
	}
	admins := make(map[int64]bool, len(cfg.AdminIDs))
	for _, id := range cfg.AdminIDs {
		admins[id] = true
	}
	b := &tgBot{
		cfg:    cfg,
		mgr:    mgr,
		admins: admins,
		client: &http.Client{Timeout: 40 * time.Second},
	}
	go b.pollLoop(ctx)
}

func (b *tgBot) pollLoop(ctx context.Context) {
	log.Printf("telegram bot polling started (%d admin(s))", len(b.admins))
	var offset int64
	// Skip stale updates from before startup.
	if ups, err := b.getUpdates(ctx, -1, 0); err == nil && len(ups) > 0 {
		offset = ups[len(ups)-1].UpdateID + 1
	}

	for ctx.Err() == nil {
		ups, err := b.getUpdates(ctx, offset, 30)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			time.Sleep(3 * time.Second)
			continue
		}
		for _, u := range ups {
			if u.UpdateID >= offset {
				offset = u.UpdateID + 1
			}
			b.handleUpdate(ctx, u)
		}
	}
}

func (b *tgBot) apiURL(method string) string {
	return "https://api.telegram.org/bot" + b.cfg.Token + "/" + method
}

func (b *tgBot) getUpdates(ctx context.Context, offset int64, timeout int) ([]tgUpdate, error) {
	form := url.Values{
		"timeout":         {strconv.Itoa(timeout)},
		"allowed_updates": {`["message","callback_query"]`},
	}
	if offset != 0 {
		form.Set("offset", strconv.FormatInt(offset, 10))
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, b.apiURL("getUpdates"), strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := b.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var env struct {
		OK     bool       `json:"ok"`
		Result []tgUpdate `json:"result"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&env); err != nil {
		return nil, err
	}
	if !env.OK {
		return nil, fmt.Errorf("telegram getUpdates returned ok=false")
	}
	return env.Result, nil
}

func (b *tgBot) call(ctx context.Context, method string, payload map[string]any) {
	body, _ := json.Marshal(payload)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, b.apiURL(method), bytes.NewReader(body))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := b.client.Do(req)
	if err == nil {
		resp.Body.Close()
	}
}

func (b *tgBot) sendMsg(ctx context.Context, chatID int64, text string, kb [][]tgButton) {
	p := map[string]any{
		"chat_id":    chatID,
		"text":       text,
		"parse_mode": "HTML",
	}
	if len(kb) > 0 {
		p["reply_markup"] = map[string]any{"inline_keyboard": kb}
	}
	b.call(ctx, "sendMessage", p)
}

func (b *tgBot) editMsg(ctx context.Context, chatID, msgID int64, text string, kb [][]tgButton) {
	p := map[string]any{
		"chat_id":    chatID,
		"message_id": msgID,
		"text":       text,
		"parse_mode": "HTML",
	}
	if len(kb) > 0 {
		p["reply_markup"] = map[string]any{"inline_keyboard": kb}
	}
	b.call(ctx, "editMessageText", p)
}

func (b *tgBot) sendDoc(ctx context.Context, chatID int64, filename string, data []byte, caption string) {
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	_ = mw.WriteField("chat_id", strconv.FormatInt(chatID, 10))
	if caption != "" {
		_ = mw.WriteField("caption", caption)
	}
	fw, err := mw.CreateFormFile("document", filename)
	if err != nil {
		return
	}
	_, _ = fw.Write(data)
	_ = mw.Close()

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, b.apiURL("sendDocument"), &buf)
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	resp, err := b.client.Do(req)
	if err == nil {
		resp.Body.Close()
	}
}

func (b *tgBot) handleUpdate(ctx context.Context, u tgUpdate) {
	if u.Message != nil && u.Message.From != nil {
		if u.Message.Chat.Type != "private" {
			return
		}
		if !b.admins[u.Message.From.ID] {
			b.sendMsg(ctx, u.Message.Chat.ID, fmt.Sprintf("Unauthorized. Your Telegram ID: <code>%d</code>", u.Message.From.ID), nil)
			return
		}
		b.handleCommand(ctx, u.Message.Chat.ID, strings.TrimSpace(u.Message.Text))
		return
	}

	if u.Callback != nil && u.Callback.From != nil && u.Callback.Message != nil {
		b.call(ctx, "answerCallbackQuery", map[string]any{"callback_query_id": u.Callback.ID})
		if u.Callback.Message.Chat.Type != "private" || !b.admins[u.Callback.From.ID] {
			return
		}
		b.handleCallback(ctx, u.Callback.Message.Chat.ID, u.Callback.Message.MessageID, u.Callback.Data)
	}
}

func (b *tgBot) handleCommand(ctx context.Context, chatID int64, text string) {
	fields := strings.Fields(text)
	if len(fields) == 0 {
		return
	}
	cmd := strings.SplitN(fields[0], "@", 2)[0]
	switch cmd {
	case "/start", "/menu":
		b.sendMainMenu(ctx, chatID, 0)
	case "/nodes":
		b.sendNodesMenu(ctx, chatID, 0)
	case "/list":
		node := "local"
		if len(fields) > 1 {
			node = fields[1]
		}
		b.sendInstancesMenu(ctx, chatID, 0, node)
	case "/test":
		node := "local"
		if len(fields) > 1 {
			node = fields[1]
		}
		b.runAndReplyTest(ctx, chatID, node, "all")
	case "/add":
		if len(fields) < 4 {
			b.sendMsg(ctx, chatID, "Usage: <code>/add &lt;node&gt; &lt;psiphon|tor|both&gt; &lt;COUNTRY&gt;</code>", nil)
			return
		}
		b.runAddInstance(ctx, chatID, fields[1], fields[2], fields[3])
	case "/backup":
		node := "local"
		if len(fields) > 1 {
			node = fields[1]
		}
		b.sendBackup(ctx, chatID, node)
	case "/help":
		b.sendHelp(ctx, chatID)
	default:
		b.sendMainMenu(ctx, chatID, 0)
	}
}

func (b *tgBot) sendMainMenu(ctx context.Context, chatID, msgID int64) {
	nodes := b.mgr.ListNodes(ctx)
	online := 0
	totalTunnels := 0
	for _, n := range nodes {
		if n.Online {
			online++
			totalTunnels += n.TotalCount
		}
	}
	text := fmt.Sprintf("<b>OrbitalX Control Hub</b>\nOnline nodes: <b>%d/%d</b> | Tunnels: <b>%d</b>", online, len(nodes), totalTunnels)
	kb := [][]tgButton{
		{{Text: "🖥 Servers (Nodes)", CallbackData: "nodes"}, {Text: "⚡ Test All Online", CallbackData: "test_all_nodes"}},
		{{Text: "💾 Backup Local", CallbackData: "backup:local"}, {Text: "❓ Help", CallbackData: "help"}},
	}
	if msgID > 0 {
		b.editMsg(ctx, chatID, msgID, text, kb)
	} else {
		b.sendMsg(ctx, chatID, text, kb)
	}
}

func (b *tgBot) sendNodesMenu(ctx context.Context, chatID, msgID int64) {
	nodes := b.mgr.ListNodes(ctx)
	kb := make([][]tgButton, 0, len(nodes)+1)
	for _, n := range nodes {
		dot := "🔴"
		label := fmt.Sprintf("%s %s (offline)", dot, n.Name)
		if n.Online {
			dot = "🟢"
			tag := ""
			if n.IsLocal {
				tag = " [Main]"
			}
			label = fmt.Sprintf("%s %s%s (%d/%d active)", dot, n.Name, tag, n.ActiveCount, n.TotalCount)
		}
		kb = append(kb, []tgButton{{Text: label, CallbackData: "node:" + n.Name}})
	}
	kb = append(kb, []tgButton{{Text: "🔄 Refresh", CallbackData: "nodes"}, {Text: "⬅️ Menu", CallbackData: "menu"}})
	text := "<b>Select a Server (Node):</b>"
	if msgID > 0 {
		b.editMsg(ctx, chatID, msgID, text, kb)
	} else {
		b.sendMsg(ctx, chatID, text, kb)
	}
}

func (b *tgBot) sendNodeCard(ctx context.Context, chatID, msgID int64, node string) {
	var info *NodeInfo
	for _, n := range b.mgr.ListNodes(ctx) {
		if n.Name == node {
			c := n
			info = &c
			break
		}
	}
	if info == nil {
		b.editMsg(ctx, chatID, msgID, "Node not found.", [][]tgButton{{{Text: "⬅️ Nodes", CallbackData: "nodes"}}})
		return
	}
	state := "🔴 Offline"
	if info.Online {
		state = fmt.Sprintf("🟢 Online (v%s, %d/%d active)", info.OrbitalXVersion, info.ActiveCount, info.TotalCount)
	}
	text := fmt.Sprintf("<b>Server: %s</b>\nStatus: %s\nHost: <code>%s</code>", html.EscapeString(node), html.EscapeString(state), html.EscapeString(info.Hostname))
	if info.Online && info.System != nil {
		text += fmt.Sprintf("\nCPU: <b>%.1f%%</b> (%d cores) | Load: <b>%.2f</b>\nRAM: <b>%d / %d MB</b> | Uptime: <b>%s</b>",
			info.System.CPUPercent, info.System.NumCPU, info.System.Load1,
			info.System.MemUsedMB, info.System.MemTotalMB, formatUptime(info.System.UptimeSec))
	}
	kb := [][]tgButton{
		{{Text: "📋 Instances", CallbackData: "list:" + node}, {Text: "➕ Add Tunnel", CallbackData: "addtype:" + node}},
		{{Text: "🧪 Test All", CallbackData: "test:" + node + ":all"}, {Text: "📄 Xray Snippet", CallbackData: "snippet:" + node}},
		{{Text: "💾 Backup", CallbackData: "backup:" + node}, {Text: "🔄 Update Core", CallbackData: "confirm_upd:" + node}},
		{{Text: "⬅️ Nodes", CallbackData: "nodes"}},
	}
	if msgID > 0 {
		b.editMsg(ctx, chatID, msgID, text, kb)
	} else {
		b.sendMsg(ctx, chatID, text, kb)
	}
}

func (b *tgBot) sendInstancesMenu(ctx context.Context, chatID, msgID int64, node string) {
	resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{Action: "list", TimeoutSec: 20})
	if err != nil || resp.ExitCode != 0 {
		errTxt := fmt.Sprintf("Failed: %v", err)
		if resp != nil && resp.Stderr != "" {
			errTxt = resp.Stderr
		}
		kb := [][]tgButton{{{Text: "⬅️ Back", CallbackData: "node:" + node}}}
		if msgID > 0 {
			b.editMsg(ctx, chatID, msgID, html.EscapeString(errTxt), kb)
		} else {
			b.sendMsg(ctx, chatID, html.EscapeString(errTxt), kb)
		}
		return
	}

	var list []executor.InstanceSummary
	_ = json.Unmarshal([]byte(resp.Stdout), &list)
	var sb strings.Builder
	fmt.Fprintf(&sb, "<b>%s — Instances (%d)</b>\n", html.EscapeString(node), len(list))
	kb := make([][]tgButton, 0, len(list)+1)
	for _, it := range list {
		icon := "🔴"
		if it.Status == "active" {
			icon = "🟢"
		} else if it.Status == "connecting" {
			icon = "🟡"
		}
		fmt.Fprintf(&sb, "%s <code>%s</code> (%s) — 127.0.0.1:%d\n", icon, html.EscapeString(it.ID), html.EscapeString(it.Landed), it.Port)
		kb = append(kb, []tgButton{{Text: fmt.Sprintf("%s %s (%d)", icon, it.ID, it.Port), CallbackData: "inst:" + node + ":" + it.ID}})
	}
	if len(list) == 0 {
		sb.WriteString("No instances yet.")
	}
	kb = append(kb, []tgButton{{Text: "🔄 Refresh", CallbackData: "list:" + node}, {Text: "⬅️ Back", CallbackData: "node:" + node}})
	if msgID > 0 {
		b.editMsg(ctx, chatID, msgID, sb.String(), kb)
	} else {
		b.sendMsg(ctx, chatID, sb.String(), kb)
	}
}

func (b *tgBot) handleCallback(ctx context.Context, chatID, msgID int64, data string) {
	parts := strings.Split(data, ":")
	switch parts[0] {
	case "menu":
		b.sendMainMenu(ctx, chatID, msgID)
	case "nodes":
		b.sendNodesMenu(ctx, chatID, msgID)
	case "help":
		b.sendHelp(ctx, chatID)
	case "node":
		if len(parts) >= 2 {
			b.sendNodeCard(ctx, chatID, msgID, parts[1])
		}
	case "list":
		if len(parts) >= 2 {
			b.sendInstancesMenu(ctx, chatID, msgID, parts[1])
		}
	case "inst":
		if len(parts) >= 3 {
			node, id := parts[1], parts[2]
			kb := [][]tgButton{
				{{Text: "▶ Start", CallbackData: "act:" + node + ":" + id + ":start"}, {Text: "⏹ Stop", CallbackData: "act:" + node + ":" + id + ":stop"}},
				{{Text: "🔄 Restart", CallbackData: "act:" + node + ":" + id + ":restart"}, {Text: "🧪 Test", CallbackData: "test:" + node + ":" + id}},
				{{Text: "📜 Logs", CallbackData: "logs:" + node + ":" + id}, {Text: "🗑 Remove", CallbackData: "confirm_rm:" + node + ":" + id}},
				{{Text: "⬅️ Back", CallbackData: "list:" + node}},
			}
			b.editMsg(ctx, chatID, msgID, fmt.Sprintf("<b>%s</b> on <b>%s</b>", html.EscapeString(id), html.EscapeString(node)), kb)
		}
	case "act":
		if len(parts) >= 4 {
			node, id, act := parts[1], parts[2], parts[3]
			go func() {
				resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{Action: act, Args: []string{id}, TimeoutSec: 60})
				if err != nil {
					b.sendMsg(ctx, chatID, html.EscapeString(err.Error()), nil)
					return
				}
				if resp.ExitCode != 0 {
					b.sendMsg(ctx, chatID, html.EscapeString(firstErr(resp)), nil)
					return
				}
				b.sendInstancesMenu(ctx, chatID, msgID, node)
			}()
		}
	case "confirm_rm":
		if len(parts) >= 3 {
			node, id := parts[1], parts[2]
			kb := [][]tgButton{{{Text: "⚠️ Confirm Remove " + id, CallbackData: "act:" + node + ":" + id + ":remove"}, {Text: "Cancel", CallbackData: "inst:" + node + ":" + id}}}
			b.editMsg(ctx, chatID, msgID, fmt.Sprintf("Remove <code>%s</code> from <b>%s</b>?", html.EscapeString(id), html.EscapeString(node)), kb)
		}
	case "addtype":
		if len(parts) >= 2 {
			node := parts[1]
			kb := [][]tgButton{
				{{Text: "Psiphon", CallbackData: "addcc:" + node + ":create-psiphon"}, {Text: "Tor", CallbackData: "addcc:" + node + ":create-tor"}},
				{{Text: "Both (Tor + Psiphon)", CallbackData: "addcc:" + node + ":create"}},
				{{Text: "⬅️ Back", CallbackData: "node:" + node}},
			}
			b.editMsg(ctx, chatID, msgID, fmt.Sprintf("Choose tunnel type for <b>%s</b>:", html.EscapeString(node)), kb)
		}
	case "addcc":
		if len(parts) >= 3 {
			node, action := parts[1], parts[2]
			kb := make([][]tgButton, 0, 5)
			row := []tgButton{}
			for _, cc := range popularCountries {
				if cc == "ANY" && action != "create-psiphon" {
					continue
				}
				row = append(row, tgButton{Text: cc, CallbackData: "docreate:" + node + ":" + action + ":" + cc})
				if len(row) == 4 {
					kb = append(kb, row)
					row = []tgButton{}
				}
			}
			if len(row) > 0 {
				kb = append(kb, row)
			}
			kb = append(kb, []tgButton{{Text: "⬅️ Back", CallbackData: "addtype:" + node}})
			b.editMsg(ctx, chatID, msgID, "Select country:", kb)
		}
	case "docreate":
		if len(parts) >= 4 {
			node, action, cc := parts[1], parts[2], parts[3]
			b.editMsg(ctx, chatID, msgID, fmt.Sprintf("⏳ Creating %s (%s) on <b>%s</b>...", html.EscapeString(action), html.EscapeString(cc), html.EscapeString(node)), nil)
			go b.runAddInstance(ctx, chatID, node, action, cc)
		}
	case "test":
		if len(parts) >= 3 {
			go b.runAndReplyTest(ctx, chatID, parts[1], parts[2])
		}
	case "logs":
		if len(parts) >= 3 {
			go b.sendLogs(ctx, chatID, parts[1], parts[2])
		}
	case "test_all_nodes":
		go func() {
			for _, n := range b.mgr.ListNodes(ctx) {
				if n.Online && n.TotalCount > 0 {
					b.runAndReplyTest(ctx, chatID, n.Name, "all")
				}
			}
		}()
	case "snippet":
		if len(parts) >= 2 {
			node := parts[1]
			go func() {
				resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{Action: "xray-snippet", TimeoutSec: 20})
				if err != nil || resp.ExitCode != 0 {
					b.sendMsg(ctx, chatID, "Failed to get xray-snippet.", nil)
					return
				}
				if len(resp.Stdout) > 3500 {
					b.sendDoc(ctx, chatID, node+"-xray-snippet.json", []byte(resp.Stdout), "Xray snippet for "+node)
				} else {
					b.sendMsg(ctx, chatID, "<pre>"+html.EscapeString(resp.Stdout)+"</pre>", nil)
				}
			}()
		}
	case "backup":
		if len(parts) >= 2 {
			go b.sendBackup(ctx, chatID, parts[1])
		}
	case "confirm_upd":
		if len(parts) >= 2 {
			node := parts[1]
			kb := [][]tgButton{
				{{Text: "🔄 Update (Current Channel)", CallbackData: "doupd:" + node + ":current"}},
				{{Text: "🧪 Switch to Beta", CallbackData: "doupd:" + node + ":beta"}, {Text: "🛡 Switch to Stable", CallbackData: "doupd:" + node + ":main"}},
				{{Text: "Cancel", CallbackData: "node:" + node}},
			}
			b.editMsg(ctx, chatID, msgID, fmt.Sprintf("Update OrbitalX on <b>%s</b>:", html.EscapeString(node)), kb)
		}
	case "doupd":
		if len(parts) >= 2 {
			node := parts[1]
			var args []string
			chLabel := "current"
			if len(parts) >= 3 {
				switch parts[2] {
				case "beta":
					args = []string{"--beta"}
					chLabel = "beta"
				case "main":
					args = []string{"--main"}
					chLabel = "main"
				}
			}
			b.editMsg(ctx, chatID, msgID, fmt.Sprintf("⏳ Updating <b>%s</b> (%s)...", html.EscapeString(node), html.EscapeString(chLabel)), nil)
			go func() {
				resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{Action: "update", Args: args, TimeoutSec: 180})
				if err != nil {
					b.sendMsg(ctx, chatID, html.EscapeString(err.Error()), nil)
					return
				}
				msg := resp.Stdout
				if resp.ExitCode != 0 {
					msg = firstErr(resp)
				}
				b.sendMsg(ctx, chatID, "<pre>"+html.EscapeString(msg)+"</pre>", nil)
			}()
		}
	}
}

func (b *tgBot) runAddInstance(ctx context.Context, chatID int64, node, kind, cc string) {
	action := kind
	switch strings.ToLower(kind) {
	case "psiphon":
		action = "create-psiphon"
	case "tor":
		action = "create-tor"
	case "both":
		action = "create"
	}
	resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{
		Action:     action,
		Args:       []string{strings.ToUpper(cc)},
		TimeoutSec: 120,
	})
	if err != nil {
		b.sendMsg(ctx, chatID, "Error: "+html.EscapeString(err.Error()), nil)
		return
	}
	out := resp.Stdout
	if resp.ExitCode != 0 && firstErr(resp) != "" {
		out += "\n" + firstErr(resp)
	}
	b.sendMsg(ctx, chatID, fmt.Sprintf("<b>%s</b>\n<pre>%s</pre>", html.EscapeString(node), html.EscapeString(strings.TrimSpace(out))), nil)
}

func (b *tgBot) runAndReplyTest(ctx context.Context, chatID int64, node, target string) {
	resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{Action: "test", Args: []string{target}, TimeoutSec: 90})
	if err != nil || resp.ExitCode != 0 {
		b.sendMsg(ctx, chatID, fmt.Sprintf("<b>%s</b> test failed: %s", html.EscapeString(node), html.EscapeString(fmt.Sprint(err))), nil)
		return
	}
	var results []struct {
		ID      string `json:"id"`
		OK      bool   `json:"ok"`
		Latency int    `json:"latency_ms"`
		IP      string `json:"ip"`
		Region  string `json:"region"`
		Gemini  string `json:"gemini"`
		Error   string `json:"error"`
	}
	if json.Unmarshal([]byte(resp.Stdout), &results) != nil {
		b.sendMsg(ctx, chatID, "<pre>"+html.EscapeString(resp.Stdout)+"</pre>", nil)
		return
	}
	var sb strings.Builder
	fmt.Fprintf(&sb, "<b>%s — Probe Results</b>\n", html.EscapeString(node))
	for _, r := range results {
		if r.OK {
			fmt.Fprintf(&sb, "✅ <code>%s</code> | %dms | <code>%s</code> (%s) | Gemini: %s\n",
				html.EscapeString(r.ID), r.Latency, html.EscapeString(r.IP), html.EscapeString(r.Region), html.EscapeString(r.Gemini))
		} else {
			fmt.Fprintf(&sb, "❌ <code>%s</code> | %s\n", html.EscapeString(r.ID), html.EscapeString(r.Error))
		}
	}
	if len(results) == 0 {
		sb.WriteString("No instances.")
	}
	b.sendMsg(ctx, chatID, sb.String(), nil)
}

func (b *tgBot) sendBackup(ctx context.Context, chatID int64, node string) {
	resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{Action: "backup", TimeoutSec: 60})
	if err != nil || resp.ExitCode != 0 || resp.FileB64 == "" {
		b.sendMsg(ctx, chatID, fmt.Sprintf("Backup failed on %s.", html.EscapeString(node)), nil)
		return
	}
	raw, err := base64.StdEncoding.DecodeString(resp.FileB64)
	if err != nil {
		b.sendMsg(ctx, chatID, "Failed to decode backup.", nil)
		return
	}
	b.sendDoc(ctx, chatID, resp.FileName, raw, "OrbitalX backup from "+node)
}

func (b *tgBot) sendHelp(ctx context.Context, chatID int64) {
	msg := "<b>OrbitalX Bot Commands</b>\n" +
		"/menu — Main menu\n" +
		"/nodes — Server list\n" +
		"/list [node] — List instances\n" +
		"/test [node] — Probe latency, Exit IP & Gemini\n" +
		"/add &lt;node&gt; &lt;psiphon|tor|both&gt; &lt;COUNTRY&gt;\n" +
		"/backup [node] — Download backup archive"
	b.sendMsg(ctx, chatID, msg, nil)
}

func (b *tgBot) sendLogs(ctx context.Context, chatID int64, node, id string) {
	resp, err := b.mgr.Execute(ctx, node, &proto.CommandRequest{
		Action:     "logs",
		Args:       []string{id, "40"},
		TimeoutSec: 20,
	})
	if err != nil || resp.ExitCode != 0 {
		msg := fmt.Sprintf("Failed to read logs for %s on %s", id, node)
		if resp != nil && resp.Error != "" {
			msg += ": " + resp.Error
		}
		b.sendMsg(ctx, chatID, html.EscapeString(msg), nil)
		return
	}
	txt := strings.TrimSpace(resp.Stdout)
	if txt == "" {
		txt = "(log is empty)"
	}
	if len(txt) > 3500 {
		txt = txt[len(txt)-3500:]
	}
	b.sendMsg(ctx, chatID, fmt.Sprintf("<b>%s — %s logs</b>\n<pre>%s</pre>", html.EscapeString(node), html.EscapeString(id), html.EscapeString(txt)), nil)
}

func formatUptime(sec uint64) string {
	days := sec / 86400
	hours := (sec % 86400) / 3600
	mins := (sec % 3600) / 60
	if days > 0 {
		return fmt.Sprintf("%dd %dh", days, hours)
	}
	if hours > 0 {
		return fmt.Sprintf("%dh %dm", hours, mins)
	}
	return fmt.Sprintf("%dm", mins)
}
