package main

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/danielpaulus/go-ios/ios"
	"github.com/danielpaulus/go-ios/ios/instruments"
)

const infoPlist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.app</string></dict></plist>`

func ipa(t *testing.T, files ...string) string {
	t.Helper()
	file := filepath.Join(t.TempDir(), "app.ipa")
	var b bytes.Buffer
	z := zip.NewWriter(&b)
	for _, name := range append([]string{"Payload/A.app/Info.plist"}, files...) {
		w, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if strings.HasSuffix(name, "Info.plist") {
			_, _ = w.Write([]byte(infoPlist))
		}
		if name == "speedrun-agent" {
			_, _ = w.Write([]byte("0123456789abcdef\n"))
		}
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, b.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	return file
}

func TestReadHelper(t *testing.T) {
	h, err := readHelper(ipa(t, "Payload/A.app/PlugIns/T.xctest/Info.plist"))
	if err != nil || h.bundle != "com.example.app" || h.xctest != "T.xctest" || len(h.sum) != 64 {
		t.Fatalf("got %+v, %v", h, err)
	}
	if _, err := readHelper(ipa(t)); err == nil || !strings.Contains(err.Error(), "is not speedrun's helper") {
		t.Fatalf("an app without a test bundle was taken: %v", err)
	}
	if _, err := readHelper(""); err == nil || !strings.Contains(err.Error(), "build-iphone.sh") {
		t.Fatalf("no file: %v", err)
	}
}

func TestHelperMatches(t *testing.T) {
	const test = "Payload/A.app/PlugIns/T.xctest/Info.plist"
	h, err := readHelper(ipa(t, test, "speedrun-agent"))
	if err != nil || h.source != "0123456789abcdef" {
		t.Fatalf("got %+v, %v", h, err)
	}
	if err := h.matches("0123456789abcdef"); err != nil {
		t.Fatalf("its own version was refused: %v", err)
	}
	if err := h.matches(""); err != nil {
		t.Fatalf("a build that names no version refused it: %v", err)
	}
	old, err := readHelper(ipa(t, test))
	if err != nil {
		t.Fatal(err)
	}
	for _, other := range []helperFile{h, old} {
		if err := other.matches("fedcba9876543210"); err == nil || !strings.Contains(err.Error(), "another version") {
			t.Fatalf("%q was taken: %v", other.source, err)
		}
	}
}

func TestReadApp(t *testing.T) {
	id, flutter, err := readApp(ipa(t, "Payload/A.app/Frameworks/Flutter.framework/Flutter"))
	if err != nil || id != "com.example.app" || !flutter {
		t.Fatalf("got %q %v %v", id, flutter, err)
	}
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "Info.plist"), []byte(infoPlist), 0o600); err != nil {
		t.Fatal(err)
	}
	if id, flutter, err = readApp(dir); err != nil || id != "com.example.app" || flutter {
		t.Fatalf("an .app folder: %q %v %v", id, flutter, err)
	}
}

func TestProgress(t *testing.T) {
	if done, err := progress(map[string]any{"Status": "CreatingContainer", "PercentComplete": 20}); done || err != nil {
		t.Fatal(done, err)
	}
	if done, err := progress(map[string]any{"Status": "Complete"}); !done || err != nil {
		t.Fatal(done, err)
	}
	_, err := progress(map[string]any{"Error": "ApplicationVerificationFailed", "ErrorDescription": "no profile"})
	if err == nil || err.Error() != "ApplicationVerificationFailed: no profile" {
		t.Fatal(err)
	}
}

func TestRequests(t *testing.T) {
	body := `{"op":"launch","bundle":"com.example.app","args":["-a","1"],"env":{"K":"v"},"kill":true}`
	wire := append(binary.BigEndian.AppendUint32(nil, uint32(len(body))), body...)
	q, err := readRequest(bytes.NewReader(wire))
	if err != nil || q.Op != "launch" || q.Args[1] != "1" || q.Env["K"] != "v" || !q.Kill {
		t.Fatalf("got %+v, %v", q, err)
	}
	if _, err := readRequest(bytes.NewReader(wire[:10])); err == nil {
		t.Fatal("a cut request was taken")
	}
	if _, err := readRequest(bytes.NewReader([]byte{0xff, 0xff, 0xff, 0xff})); err == nil || err.Error() != "request too long" {
		t.Fatal(err)
	}
	var b bytes.Buffer
	if err := writeReply(&b, reply{Error: "no"}); err != nil || int(binary.BigEndian.Uint32(b.Bytes())) != b.Len()-4 {
		t.Fatal(err, b.Len())
	}
	if a := (&phone{}).do(request{Op: "fly"}); a.Error == "" {
		t.Fatal("an unknown command passed")
	}
}

func TestOnlyRun(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if err := onlyRun("one"); err != nil {
		t.Fatal(err)
	}
	if err := onlyRun("two"); err != nil {
		t.Fatalf("another phone: %v", err)
	}
	if err := onlyRun("two"); err == nil || !strings.Contains(err.Error(), "another speedrun run") {
		t.Fatalf("a second run on one phone: %v", err)
	}
}

func TestWired(t *testing.T) {
	device := func(id int, way string) ios.DeviceEntry {
		return ios.DeviceEntry{DeviceID: id, Properties: ios.DeviceProperties{SerialNumber: "A", ConnectionType: way}}
	}
	if got := wired([]ios.DeviceEntry{device(1, "Network"), device(2, "USB")}); len(got) != 1 || got[0].DeviceID != 2 {
		t.Fatalf("the phone on Wi-Fi was not left out: %v", got)
	}
}

func TestPidOf(t *testing.T) {
	running := []instruments.ProcessInfo{
		{Pid: 1, RealAppName: "/usr/libexec/App"},
		{Pid: 2, RealAppName: "/private/var/containers/Bundle/Application/X/App.app/PlugIns/Widget.appex/Widget"},
		{Pid: 3, RealAppName: "/private/var/containers/Bundle/Application/X/App.app/App"},
	}
	if pid := pidOf(running, "/private/var/containers/Bundle/Application/X/App.app", "App"); pid != 3 {
		t.Fatalf("pid %d, want 3", pid)
	}
	if pid := pidOf(running[:2], "/var/containers/Bundle/Application/X/App.app", "App"); pid != 0 {
		t.Fatalf("pid %d, want none", pid)
	}
}

func TestUntilVerified(t *testing.T) {
	no := errors.New("its profile has not been explicitly trusted by the user")
	for _, c := range []struct {
		name  string
		wait  time.Duration
		says  []error
		calls int
		ok    bool
	}{
		{"verified the third time", time.Minute, []error{no, no, nil}, 3, true},
		{"another error", time.Minute, []error{errors.New("no such app"), nil}, 1, false},
		{"never", -time.Second, []error{no, nil}, 1, false},
	} {
		calls := 0
		err := untilVerified(context.Background(), c.wait, 0, func() error { calls++; return c.says[calls-1] })
		if calls != c.calls || (err == nil) != c.ok {
			t.Errorf("%s: %d starts and %v, want %d", c.name, calls, err, c.calls)
		}
	}
}

// What go-ios 1.3.2 returns for a helper that iOS refuses to start names no reason.
func TestWithReason(t *testing.T) {
	bare := fmt.Errorf("cannot start test runner: %w", errors.New("launchApp: failed to get PID: pidFromResponse: could not get pid from response"))
	if refusal(bare) {
		t.Fatal("taken for a refusal with no reason given")
	}
	no := errors.New("The request was denied by service delegate (SBMainWorkspace) for reason: Security (its profile has not been explicitly trusted by the user)")
	if err := withReason(bare, func() error { return no }); !refusal(err) || !errors.Is(err, bare) {
		t.Fatalf("got %v", err)
	}
	now := withReason(bare, func() error { return nil })
	if refusal(now) || !errors.Is(now, errStartsNow) {
		t.Fatalf("started on its own, and got %v", now)
	}
	for _, c := range []struct {
		says  []error
		calls int
		ok    bool
	}{{[]error{now, nil}, 2, true}, {[]error{now, now, now, now}, 4, false}} {
		calls := 0
		err := untilVerified(context.Background(), time.Minute, 0, func() error { calls++; return c.says[calls-1] })
		if calls != c.calls || (err == nil) != c.ok {
			t.Errorf("%d starts and %v, want %d", calls, err, c.calls)
		}
	}
	other := errors.New("the tunnel is gone")
	if err := withReason(other, func() error { t.Fatal("asked"); return nil }); err != other {
		t.Fatalf("got %v", err)
	}
	locked := errors.New("RequestDenied: denied by service delegate (SBMainWorkspace) for reason: Locked (the device was not, or could not be, unlocked)")
	if refusal(withReason(bare, func() error { return locked })) {
		t.Fatal("a locked phone is waited for")
	}
}

func TestWithin(t *testing.T) {
	asked := 0
	if !within(time.Minute, 0, func() bool { asked++; return asked == 3 }) || asked != 3 {
		t.Fatalf("asked %d times", asked)
	}
	if within(-time.Second, 0, func() bool { asked++; return false }) || asked != 4 {
		t.Fatal("not once, or for ever")
	}
}
