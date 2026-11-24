// The native launcher supplies a clean environment and a private broker on fd 3.
package main

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"

	fly "github.com/superfly/fly-go"
	"github.com/superfly/fly-go/flaps"
	"github.com/superfly/fly-go/tokens"
	"github.com/superfly/flyctl/internal/command/status"
	"github.com/superfly/flyctl/internal/config"
	"github.com/superfly/flyctl/internal/flapsutil"
	"github.com/superfly/flyctl/internal/flyutil"
	"github.com/superfly/flyctl/iostreams"
	"github.com/superfly/macaroon"
	"github.com/superfly/macaroon/flyio"
	"github.com/superfly/macaroon/resset"
	"golang.org/x/term"
)

const version = "0.5.16-irnbru.1"
const usage = "fly status --app APP\nfly auth import --app APP\nfly auth forget --app APP"

var appName = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)

type invocation struct {
	Op    string `json:"op"`
	App   string `json:"app"`
	Value string `json:"value,omitempty"`
}

func parse(args []string) (invocation, error) {
	var op string
	switch {
	case len(args) == 3 && args[0] == "status":
		op = "use"
	case len(args) == 4 && args[0] == "auth" && args[1] == "import":
		op = "save"
	case len(args) == 4 && args[0] == "auth" && args[1] == "forget":
		op = "delete"
	default:
		return invocation{}, errors.New(usage)
	}
	flag, app := args[len(args)-2], args[len(args)-1]
	if (flag != "--app" && flag != "-a") || !appName.MatchString(app) {
		return invocation{}, errors.New(usage)
	}
	return invocation{Op: op, App: app}, nil
}
func broker(req invocation) (string, error) {
	fd := os.NewFile(3, "IrnBru")
	if fd == nil {
		return "", errors.New("missing IrnBru credential broker")
	}
	defer fd.Close()
	payload, err := json.Marshal(req)
	if err != nil {
		return "", err
	}
	if err = binary.Write(fd, binary.BigEndian, uint32(len(payload))); err != nil {
		return "", err
	}
	if _, err = fd.Write(payload); err != nil {
		return "", err
	}
	var size uint32
	if err = binary.Read(fd, binary.BigEndian, &size); err != nil {
		return "", err
	}
	if size == 0 || size > 256*1024 {
		return "", errors.New("invalid IrnBru reply")
	}
	data := make([]byte, size)
	if _, err = io.ReadFull(fd, data); err != nil {
		return "", err
	}
	var reply struct {
		Ok    bool
		Value string
		Error string
	}
	if err = json.Unmarshal(data, &reply); err != nil {
		return "", err
	}
	if !reply.Ok {
		return "", errors.New(reply.Error)
	}
	return reply.Value, nil
}

type statusTransport struct {
	app  string
	next http.RoundTripper
}

func (s statusTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	u := r.URL
	allowed := (u.Host == "api.fly.io" && u.Path == "/graphql" && r.Method == "POST") || (u.Host == "api.machines.dev" && u.Path == "/v1/apps/"+s.app+"/machines" && r.Method == "GET")
	if !allowed || u.Scheme != "https" || u.User != nil || u.RawPath != "" || r.Host != "" && r.Host != u.Host {
		return nil, errors.New("unexpected Fly status destination")
	}
	res, err := s.next.RoundTrip(r)
	if err != nil {
		return nil, err
	}
	if res.StatusCode >= 300 && res.StatusCode < 400 {
		res.Body.Close()
		return nil, errors.New("Fly status request redirected")
	}
	return res, nil
}
func apiClient(auth *tokens.Tokens, transport statusTransport) *fly.Client {
	return fly.NewClientFromOptions(fly.ClientOptions{Name: "irnbru-fly", Version: version, BaseURL: "https://api.fly.io", Tokens: auth, Transport: &fly.Transport{UnderlyingTransport: transport}})
}
func scopedToken(ctx context.Context, app, supplied string, next http.RoundTripper) (string, error) {
	perm, discharges, err := flyio.ParsePermissionAndDischargeTokens(supplied)
	if err != nil {
		return "", errors.New("supply a Fly permission token for this app")
	}
	mac, err := macaroon.Decode(perm)
	if err != nil {
		return "", errors.New("invalid Fly permission token")
	}
	// Send only the selected permission bundle during enrollment, even if the
	// supplied authorization header also contained a personal OAuth token.
	header := macaroon.ToAuthorizationHeader(append([][]byte{perm}, discharges...)...)
	client := apiClient(tokens.Parse(header), statusTransport{app, next})
	info, err := client.GetAppCompact(ctx, app)
	if err != nil || info == nil || info.Name != app || info.InternalNumericID <= 0 {
		return "", errors.New("could not verify the selected Fly app")
	}
	if err = mac.Add(&flyio.Apps{Apps: resset.New[uint64](resset.ActionRead, uint64(info.InternalNumericID))}); err != nil {
		return "", errors.New("cannot scope the Fly credential")
	}
	perm, err = mac.Encode()
	if err != nil {
		return "", errors.New("cannot encode the scoped Fly credential")
	}
	return macaroon.ToAuthorizationHeader(append([][]byte{perm}, discharges...)...), nil
}
func show(ctx context.Context, app, token string, next http.RoundTripper, streams *iostreams.IOStreams) error {
	transport := statusTransport{app, next}
	auth := tokens.Parse(token)
	client := apiClient(auth, transport)
	machines, err := flaps.NewWithOptions(ctx, flaps.NewClientOpts{Tokens: auth, Transport: transport})
	if err != nil {
		return err
	}
	ctx = iostreams.NewContext(ctx, streams)
	ctx = config.NewContext(ctx, &config.Config{})
	ctx = flyutil.NewContextWithClient(ctx, client)
	ctx = flapsutil.NewContextWithClient(ctx, machines)
	info, err := client.GetAppCompact(ctx, app)
	if err != nil {
		return errors.New("Fly could not read the app with its enrolled token")
	}
	if info == nil || info.Name != app || info.Organization == nil {
		return errors.New("unexpected Fly app identity")
	}
	if err := status.RenderMachineStatus(ctx, info, streams.Out); err != nil {
		return errors.New("Fly could not read Machine status with the enrolled token")
	}
	return nil
}
func run(args []string) error {
	if len(args) == 1 && (args[0] == "version" || args[0] == "--version") {
		fmt.Println(version)
		return nil
	}
	if len(args) == 0 || len(args) == 1 && (args[0] == "--help" || args[0] == "help") {
		fmt.Println(usage)
		return nil
	}
	req, err := parse(args)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	tr := http.DefaultTransport.(*http.Transport).Clone()
	tr.Proxy = nil
	if req.Op == "save" {
		var value []byte
		if term.IsTerminal(int(os.Stdin.Fd())) {
			fmt.Fprint(os.Stderr, "Scoped Fly token: ")
			value, err = term.ReadPassword(int(os.Stdin.Fd()))
			fmt.Fprintln(os.Stderr)
		} else {
			value, err = io.ReadAll(io.LimitReader(os.Stdin, 65537))
		}
		if err != nil || len(value) > 65536 {
			return errors.New("could not read Fly token")
		}
		req.Value, err = scopedToken(ctx, req.App, strings.TrimSpace(string(value)), tr)
		if err != nil {
			return err
		}
		if req.Value == "" {
			return errors.New("empty Fly token")
		}
	}
	token, err := broker(req)
	if err != nil {
		return err
	}
	if req.Op != "use" {
		return nil
	}
	if token == "" {
		return errors.New("enroll an app token with fly auth import --app APP")
	}
	return show(ctx, req.App, token, tr, iostreams.System())
}
func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
