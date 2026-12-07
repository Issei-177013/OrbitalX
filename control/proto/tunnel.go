package proto

import (
	"context"
	"encoding/json"
	"fmt"

	"google.golang.org/grpc"
	"google.golang.org/grpc/encoding"
)

const CodecName = "json"

func init() {
	encoding.RegisterCodec(jsonCodec{})
}

type jsonCodec struct{}

func (jsonCodec) Marshal(v any) ([]byte, error) { return json.Marshal(v) }
func (jsonCodec) Unmarshal(data []byte, v any) error { return json.Unmarshal(data, v) }
func (jsonCodec) Name() string { return CodecName }

type SystemStats struct {
	CPUPercent float64 `json:"cpu_percent"`
	MemUsedMB  uint64  `json:"mem_used_mb"`
	MemTotalMB uint64  `json:"mem_total_mb"`
	Load1      float64 `json:"load_1"`
	UptimeSec  uint64  `json:"uptime_sec"`
	NumCPU     int     `json:"num_cpu"`
}

type Heartbeat struct {
	OrbitalXVersion string       `json:"orbitalx_version"`
	Hostname        string       `json:"hostname"`
	ActiveCount     int          `json:"active_count"`
	TotalCount      int          `json:"total_count"`
	System          *SystemStats `json:"system,omitempty"`
}

type CommandRequest struct {
	RequestID  string   `json:"request_id"`
	Action     string   `json:"action"`
	Args       []string `json:"args,omitempty"`
	StdinData  string   `json:"stdin_data,omitempty"`
	TimeoutSec int      `json:"timeout_sec,omitempty"`
}

type CommandResponse struct {
	RequestID string `json:"request_id"`
	ExitCode  int    `json:"exit_code"`
	Stdout    string `json:"stdout,omitempty"`
	Stderr    string `json:"stderr,omitempty"`
	FileName  string `json:"file_name,omitempty"`
	FileB64   string `json:"file_b64,omitempty"`
	Error     string `json:"error,omitempty"`
}

type NodePacket struct {
	Heartbeat *Heartbeat       `json:"heartbeat,omitempty"`
	Response  *CommandResponse `json:"response,omitempty"`
}

type HubPacket struct {
	Exec *CommandRequest `json:"exec,omitempty"`
	Ping *int64          `json:"ping,omitempty"`
}

type NodeControlServer interface {
	Connect(NodeControl_ConnectServer) error
}

type NodeControl_ConnectServer interface {
	Send(*HubPacket) error
	Recv() (*NodePacket, error)
	grpc.ServerStream
}

type NodeControlClient interface {
	Connect(ctx context.Context, opts ...grpc.CallOption) (NodeControl_ConnectClient, error)
}

type NodeControl_ConnectClient interface {
	Send(*NodePacket) error
	Recv() (*HubPacket, error)
	grpc.ClientStream
}

type nodeControlClient struct {
	cc grpc.ClientConnInterface
}

func NewNodeControlClient(cc grpc.ClientConnInterface) NodeControlClient {
	return &nodeControlClient{cc: cc}
}

func (c *nodeControlClient) Connect(ctx context.Context, opts ...grpc.CallOption) (NodeControl_ConnectClient, error) {
	opts = append([]grpc.CallOption{grpc.CallContentSubtype(CodecName)}, opts...)
	stream, err := c.cc.NewStream(ctx, &NodeControlServiceDesc.Streams[0], "/orbitalx.v1.NodeControl/Connect", opts...)
	if err != nil {
		return nil, err
	}
	return &nodeControlConnectClient{stream}, nil
}

type nodeControlConnectClient struct{ grpc.ClientStream }

func (x *nodeControlConnectClient) Send(m *NodePacket) error { return x.ClientStream.SendMsg(m) }
func (x *nodeControlConnectClient) Recv() (*HubPacket, error) {
	m := new(HubPacket)
	if err := x.ClientStream.RecvMsg(m); err != nil {
		return nil, err
	}
	return m, nil
}

type nodeControlConnectServer struct{ grpc.ServerStream }

func (x *nodeControlConnectServer) Send(m *HubPacket) error { return x.ServerStream.SendMsg(m) }
func (x *nodeControlConnectServer) Recv() (*NodePacket, error) {
	m := new(NodePacket)
	if err := x.ServerStream.RecvMsg(m); err != nil {
		return nil, err
	}
	return m, nil
}

func RegisterNodeControlServer(s grpc.ServiceRegistrar, srv NodeControlServer) {
	s.RegisterService(&NodeControlServiceDesc, srv)
}

func connectHandler(srv any, stream grpc.ServerStream) error {
	s, ok := srv.(NodeControlServer)
	if !ok {
		return fmt.Errorf("invalid NodeControlServer")
	}
	return s.Connect(&nodeControlConnectServer{stream})
}

var NodeControlServiceDesc = grpc.ServiceDesc{
	ServiceName: "orbitalx.v1.NodeControl",
	HandlerType: (*NodeControlServer)(nil),
	Streams: []grpc.StreamDesc{
		{
			StreamName:    "Connect",
			Handler:       connectHandler,
			ServerStreams: true,
			ClientStreams: true,
		},
	},
}
