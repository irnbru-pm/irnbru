package main

import (
	"bytes"
	"context"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/superfly/flyctl/iostreams"
	"github.com/superfly/macaroon"
	"github.com/superfly/macaroon/flyio"
	"github.com/superfly/macaroon/resset"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestStatus(t *testing.T) {
	var calls []string
	fake := roundTripFunc(func(r *http.Request) (*http.Response, error) {
		calls = append(calls, r.URL.String())
		if r.Header.Get("Authorization") == "" {
			t.Fatal("missing authorization")
		}
		data := "[]"
		if r.URL.Host == "api.fly.io" {
			data = `{"data":{"appcompact":{"id":"fixture","name":"fixture","hostname":"fixture.fly.dev","organization":{"slug":"example"}}}}`
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/json"}}, Body: io.NopCloser(strings.NewReader(data)), Request: r}, nil
	})
	streams := iostreams.System()
	var output bytes.Buffer
	streams.Out = &output
	if err := show(context.Background(), "fixture", "fixture-token", fake, streams); err != nil {
		t.Fatal(err)
	}
	if len(calls) != 2 || !strings.Contains(output.String(), "fixture.fly.dev") || strings.Contains(output.String(), "fixture-token") {
		t.Fatalf("unexpected status output or calls: %q %v", output.String(), calls)
	}
}
func TestUnsafeInvocations(t *testing.T) {
	for _, args := range [][]string{{"status"}, {"status", "-a", "../escape"}, {"status", "-a", "one", "--json"}, {"status", "-a", "one", "--access-token", "test"}, {"auth", "token"}, {"ssh", "console", "-a", "one"}} {
		if _, err := parse(args); err == nil {
			t.Fatal(args)
		}
	}
}
func TestTransportRejectsOtherDestinationsAndRedirects(t *testing.T) {
	touched := 0
	transport := statusTransport{"test", roundTripFunc(func(r *http.Request) (*http.Response, error) {
		touched++
		return &http.Response{StatusCode: 302, Body: io.NopCloser(strings.NewReader(""))}, nil
	})}
	for _, url := range []string{"https://elsewhere.invalid/graphql", "https://api.machines.dev/v1/apps/other/machines", "http://api.machines.dev/v1/apps/test/machines", "https://api.machines.dev/v1/apps/test/machines"} {
		r, _ := http.NewRequest("GET", url, nil)
		if _, err := transport.RoundTrip(r); err == nil {
			t.Fatal(url)
		}
	}
	if touched != 1 {
		t.Fatal(touched)
	}
}

func TestImportAttenuatesToSelectedApp(t *testing.T) {
	key := macaroon.SigningKey(bytes.Repeat([]byte{1}, 32))
	root, err := macaroon.New([]byte("fixture"), flyio.LocationPermission, key)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := root.Encode()
	if err != nil {
		t.Fatal(err)
	}
	token := macaroon.ToAuthorizationHeader(raw)
	transport := roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.String() != "https://api.fly.io/graphql" {
			t.Fatal("unexpected destination")
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/json"}}, Body: io.NopCloser(strings.NewReader(`{"data":{"appcompact":{"name":"fixture","internalNumericId":42}}}`))}, nil
	})
	scoped, err := scopedToken(context.Background(), "fixture", token, transport)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(scoped, token) {
		t.Fatal("retained input token")
	}
	perm, ds, err := flyio.ParsePermissionAndDischargeTokens(scoped)
	if err != nil {
		t.Fatal(err)
	}
	m, err := macaroon.Decode(perm)
	if err != nil {
		t.Fatal(err)
	}
	cavs, err := m.Verify(key, ds, nil)
	if err != nil {
		t.Fatal(err)
	}
	apps := macaroon.GetCaveats[*flyio.Apps](cavs)
	if len(apps) != 1 || len(apps[0].Apps) != 1 || apps[0].Apps[42] != resset.ActionRead {
		t.Fatal("missing app read caveat")
	}
	if _, err = scopedToken(context.Background(), "other", token, transport); err == nil {
		t.Fatal("accepted wrong app")
	}
}
