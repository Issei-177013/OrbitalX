package hub

import (
	"context"
	"io"
	"log"
	"strings"
	"time"

	"github.com/Issei-177013/OrbitalX/control/proto"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/peer"
	"google.golang.org/grpc/status"
)

type ctxKey string

const nodeNameCtxKey ctxKey = "nodeName"

type grpcServer struct {
	mgr *Manager
}

type authedStream struct {
	grpc.ServerStream
	ctx context.Context
}

func (s *authedStream) Context() context.Context { return s.ctx }

func authenticateStream(ctx context.Context, mgr *Manager) (string, error) {
	md, ok := metadata.FromIncomingContext(ctx)
	if !ok {
		return "", status.Error(codes.Unauthenticated, "missing metadata")
	}
	authVals := md.Get("authorization")
	if len(authVals) == 0 {
		return "", status.Error(codes.Unauthenticated, "missing authorization token")
	}
	token := strings.TrimSpace(strings.TrimPrefix(authVals[0], "Bearer "))
	nodeName, ok := mgr.Authenticate(token)
	if !ok {
		return "", status.Error(codes.Unauthenticated, "invalid node token")
	}
	return nodeName, nil
}

// StreamAuthLoggingInterceptor mirrors PasarGuard's gRPC stream middleware:
// authenticates incoming node streams, logs peer IP, and records session lifecycle.
func StreamAuthLoggingInterceptor(mgr *Manager) grpc.StreamServerInterceptor {
	return func(srv any, ss grpc.ServerStream, info *grpc.StreamServerInfo, handler grpc.StreamHandler) error {
		clientIP := "unknown"
		if p, ok := peer.FromContext(ss.Context()); ok {
			clientIP = p.Addr.String()
		}

		nodeName, err := authenticateStream(ss.Context(), mgr)
		if err != nil {
			st, _ := status.FromError(err)
			log.Printf("gRPC auth rejected ip=%s method=%s code=%s", clientIP, info.FullMethod, st.Code())
			return err
		}

		start := time.Now()
		log.Printf("gRPC stream open node=%s ip=%s method=%s", nodeName, clientIP, info.FullMethod)
		wrapped := &authedStream{
			ServerStream: ss,
			ctx:          context.WithValue(ss.Context(), nodeNameCtxKey, nodeName),
		}
		err = handler(srv, wrapped)
		if err != nil {
			st, _ := status.FromError(err)
			log.Printf("gRPC stream closed node=%s ip=%s dur=%s code=%s", nodeName, clientIP, time.Since(start).Round(time.Millisecond), st.Code())
		} else {
			log.Printf("gRPC stream closed node=%s ip=%s dur=%s code=OK", nodeName, clientIP, time.Since(start).Round(time.Millisecond))
		}
		return err
	}
}

func (s *grpcServer) Connect(stream proto.NodeControl_ConnectServer) error {
	nodeName, _ := stream.Context().Value(nodeNameCtxKey).(string)
	if nodeName == "" {
		var err error
		nodeName, err = authenticateStream(stream.Context(), s.mgr)
		if err != nil {
			return err
		}
	}

	ctx, cancel := context.WithCancel(stream.Context())
	defer cancel()

	sess := s.mgr.attachSession(nodeName, stream, cancel)
	defer s.mgr.detachSession(nodeName, sess)

	for {
		select {
		case <-ctx.Done():
			return nil
		default:
		}
		pkt, err := stream.Recv()
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
		if pkt.Heartbeat != nil {
			s.mgr.updateHeartbeat(nodeName, sess, pkt.Heartbeat)
		}
		if pkt.Response != nil {
			s.mgr.deliverResponse(sess, pkt.Response)
		}
	}
}
