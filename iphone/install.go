package main

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/danielpaulus/go-ios/ios"
	"github.com/danielpaulus/go-ios/ios/afc"
	"github.com/danielpaulus/go-ios/ios/golog"
	"github.com/danielpaulus/go-ios/ios/installationproxy"
	"github.com/danielpaulus/go-ios/ios/zipconduit"
	"howett.net/plist"
)

// installTimeout bounds one copy or one install: go-ios calls take no deadline of their own.
const installTimeout = 3 * time.Minute

// ---- the helper's file ----------------------------------------------------------------------

type helperFile struct {
	path, sum      string
	bundle, xctest string // its app id, and the test bundle inside it
	source         string // the agent's source it was built from (agent/ios/source-id.sh)
}

// agentSource is the same of the source this speedrun goes with: build.sh sets it.
var agentSource string

// matches refuses a helper built from another version. The two are made apart, on two machines, and one
// that is older starts and answers, and then does less: iOS's prompts stayed unanswered over every flow.
func (h helperFile) matches(want string) error {
	if want == "" || h.source == want {
		return nil
	}
	return fmt.Errorf("the helper %s was built from another version of speedrun (its agent is %q, this one needs %q): build it again with agent/ios/build-iphone.sh, from the version you run", h.path, h.source, want)
}

func readHelper(file string) (helperFile, error) {
	h := helperFile{path: file}
	if file == "" {
		return h, errors.New("a real iPhone needs speedrun's helper app, signed for your Apple team: make it once on a Mac with agent/ios/build-iphone.sh, then name the file with --iphone-helper or SPEEDRUN_IPHONE_HELPER")
	}
	info, names, err := readIpa(file)
	if err != nil {
		return h, err
	}
	h.bundle, h.source = info.ID, info.source
	for _, n := range names {
		if i := strings.Index(n, ".app/PlugIns/"); i >= 0 {
			if name, _, ok := strings.Cut(n[i+len(".app/PlugIns/"):], "/"); ok && strings.HasSuffix(name, ".xctest") {
				h.xctest = name
			}
		}
	}
	if h.bundle == "" || h.xctest == "" {
		return h, fmt.Errorf("%s is not speedrun's helper for a real iPhone (agent/ios/build-iphone.sh makes it)", file)
	}
	f, err := os.Open(file)
	if err != nil {
		return h, err
	}
	defer f.Close()
	sum := sha256.New()
	if _, err := io.Copy(sum, f); err != nil {
		return h, err
	}
	h.sum = hex.EncodeToString(sum.Sum(nil))
	return h, nil
}

type appInfo struct {
	ID     string `plist:"CFBundleIdentifier"`
	source string // the helper's file only: helperFile.source
}

// readIpa reads the app's Info.plist and the names of the files in an .ipa.
func readIpa(file string) (appInfo, []string, error) {
	var info appInfo
	z, err := zip.OpenReader(file)
	if err != nil {
		return info, nil, fmt.Errorf("cannot read %s: %w", file, err)
	}
	defer z.Close()
	names := make([]string, 0, len(z.File))
	for _, f := range z.File {
		names = append(names, f.Name)
		isInfo, _ := path.Match("Payload/*.app/Info.plist", f.Name)
		if !isInfo && f.Name != "speedrun-agent" {
			continue
		}
		r, err := f.Open()
		if err != nil {
			return info, nil, err
		}
		b, err := io.ReadAll(r)
		_ = r.Close()
		if err != nil {
			return info, nil, err
		}
		if !isInfo {
			info.source = strings.TrimSpace(string(b))
		} else if _, err := plist.Unmarshal(b, &info); err != nil {
			return info, nil, fmt.Errorf("%s: its Info.plist: %w", file, err)
		}
	}
	return info, names, nil
}

// readApp is readIpa for an .ipa or an .app folder: the app's id, and whether it is a Flutter app.
func readApp(file string) (id string, flutter bool, err error) {
	if strings.EqualFold(filepath.Ext(file), ".ipa") {
		info, names, err := readIpa(file)
		if err != nil {
			return "", false, err
		}
		for _, n := range names {
			flutter = flutter || strings.Contains(n, ".app/Frameworks/Flutter.framework/")
		}
		return info.ID, flutter, nil
	}
	b, err := os.ReadFile(filepath.Join(file, "Info.plist"))
	if err != nil {
		return "", false, fmt.Errorf("%s is not an .ipa or an .app: %w", file, err)
	}
	var info appInfo
	if _, err := plist.Unmarshal(b, &info); err != nil {
		return "", false, err
	}
	_, e := os.Stat(filepath.Join(file, "Frameworks", "Flutter.framework"))
	return info.ID, e == nil, nil
}

// putHelper installs the helper unless the phone has this very one: iOS gives every install a folder
// of its own, so the folder a file was last installed in tells.
func putHelper(device ios.DeviceEntry, h helperFile) (fresh bool, err error) {
	type record struct{ Sum, Path string }
	dir, err := stateDir()
	if err != nil {
		return false, err
	}
	file := filepath.Join(dir, "iphone-"+device.Properties.SerialNumber+".json")
	app, err := installed(device, h.bundle)
	if err != nil {
		return false, err
	}
	var last record
	if b, e := os.ReadFile(file); e == nil {
		_ = json.Unmarshal(b, &last)
	}
	if app != nil && last.Sum == h.sum && last.Path == app.Path() {
		return false, nil
	}
	if app != nil {
		// Another team's or an older one: iOS refuses to replace an app signed by someone else.
		if err := uninstall(device, h.bundle); err != nil {
			return false, err
		}
	}
	s := &stager{device: device}
	if err := s.installOnce(h.path); err != nil {
		return false, fmt.Errorf("cannot install the helper (is the phone in its profile, and the profile still valid?): %w", err)
	}
	if app, err = installed(device, h.bundle); err != nil || app == nil {
		return false, fmt.Errorf("the helper was installed and is not on the phone: %v", err)
	}
	b, _ := json.Marshal(record{h.sum, app.Path()})
	_ = os.WriteFile(file, b, 0o600)
	return true, nil
}

// stateDir is where speedrun keeps its agents' files, the user's alone.
func stateDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	dir := filepath.Join(home, ".speedrun", "agents")
	return dir, os.MkdirAll(dir, 0o700)
}

// ---- apps on the phone ------------------------------------------------------------------------

func installed(device ios.DeviceEntry, bundle string) (*installationproxy.AppInfo, error) {
	c, err := installationproxy.New(device)
	if err != nil {
		return nil, fmt.Errorf("cannot ask the iPhone for its apps: %w", err)
	}
	defer c.Close()
	apps, err := c.BrowseUserApps()
	if err != nil {
		return nil, fmt.Errorf("cannot ask the iPhone for its apps: %w", err)
	}
	for _, a := range apps {
		if a.CFBundleIdentifier() == bundle {
			return &a, nil
		}
	}
	return nil, nil
}

func uninstall(device ios.DeviceEntry, bundle string) error {
	c, err := installationproxy.New(device)
	if err != nil {
		return fmt.Errorf("cannot reach the iPhone's install service: %w", err)
	}
	return bounded(func() error { return c.Uninstall(bundle) }, c.Close)
}

// ---- installs, staged -------------------------------------------------------------------------

// stager installs one app again and again (clearState). Most of an install's time is sending the
// app, so the next copy goes to the phone while the flow runs, still packed, into the folder iOS
// installs from; the install that follows finds it there. iOS deletes the copy as it installs it.
// It is a full install: the app's data, its permissions and its groups go as with any other.
// After failures in a row it sends the app the plain way for the rest of the run.
type stager struct {
	device ios.DeviceEntry
	off    bool // given up on
	failed int
	serial int
	next   *stagedCopy
	swept  bool
}

type stagedCopy struct {
	file, stamp, remote string
	stop, done          chan struct{}
	err                 error // once done is closed
}

const (
	stagingDir       = "PublicStaging"
	stagingPrefix    = "speedrun-"
	stagingChunk     = 1 << 20 // every write waits for the phone's answer
	stagingGiveUp    = 2
	stagingReleaseIn = 10 * time.Second
)

// ready sends a copy of the app ahead, for the first install.
func (s *stager) ready(file string) {
	if s.off || s.next != nil || !strings.EqualFold(filepath.Ext(file), ".ipa") {
		return
	}
	if stamp, err := stampOf(file); err == nil {
		s.next = s.send(file, stamp)
	}
}

// install installs the app, `before` run just before (the old one removed), and sends the next copy.
func (s *stager) install(file string, before func() error) (staged bool, err error) {
	if !s.off && strings.EqualFold(filepath.Ext(file), ".ipa") {
		if staged, err = s.installStaged(file, before); staged || err != nil {
			return staged, err
		}
	}
	if err := before(); err != nil {
		return false, err
	}
	return false, plainInstall(s.device, file)
}

// installOnce is install for an app installed once: no next copy.
func (s *stager) installOnce(file string) error {
	s.off = true
	return plainInstall(s.device, file)
}

// installStaged: staged false and no error means it did not work, and the plain way is next.
func (s *stager) installStaged(file string, before func() error) (bool, error) {
	stamp, err := stampOf(file)
	if err != nil {
		return false, err
	}
	c := s.next
	s.next = nil
	if c != nil && (c.file != file || c.stamp != stamp) {
		s.discard(c)
		c = nil
	}
	if c == nil {
		c = s.send(file, stamp)
	}
	<-c.done
	err = c.err
	if err == nil {
		if e := before(); e != nil {
			s.next = c
			return false, e
		}
		err = installFrom(s.device, c.remote)
	}
	if err != nil {
		golog.Warn("staged install failed, sending the app the plain way", "error", err)
		_ = withFiles(s.device, nil, func(f *afc.Client) error { return f.Remove(c.remote) })
		if s.failed++; s.failed >= stagingGiveUp {
			s.off = true
			golog.Warn("staged installs are off for the rest of this run")
		}
		return false, nil
	}
	s.failed = 0
	s.next = s.send(file, stamp)
	return true, nil
}

func stampOf(file string) (string, error) {
	i, err := os.Stat(file)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%d-%d", i.Size(), i.ModTime().UnixNano()), nil
}

func (s *stager) send(file, stamp string) *stagedCopy {
	s.serial++
	c := &stagedCopy{
		file: file, stamp: stamp, stop: make(chan struct{}), done: make(chan struct{}),
		remote: path.Join(stagingDir, fmt.Sprintf("%s%d-%d.ipa", stagingPrefix, os.Getpid(), s.serial)),
	}
	sweep := !s.swept
	s.swept = true
	go func() {
		defer close(c.done)
		c.err = withFiles(s.device, c.stop, func(f *afc.Client) error {
			if sweep { // what a killed run left
				if names, err := f.List(stagingDir); err == nil {
					for _, n := range names {
						if strings.HasPrefix(n, stagingPrefix) {
							_ = f.Remove(path.Join(stagingDir, n))
						}
					}
				}
			}
			return push(f, c.file, c.remote)
		})
	}()
	return c
}

func push(f *afc.Client, file, remote string) error {
	src, err := os.Open(file)
	if err != nil {
		return err
	}
	defer src.Close()
	_ = f.MkDir(stagingDir)
	dst, err := f.Open(remote, afc.WRITE_ONLY_CREATE_TRUNC)
	if err != nil {
		return err
	}
	_, err = io.CopyBuffer(struct{ io.Writer }{dst}, struct{ io.Reader }{src}, make([]byte, stagingChunk))
	return errors.Join(err, dst.Close())
}

func (s *stager) discard(c *stagedCopy) {
	close(c.stop)
	<-c.done
	_ = withFiles(s.device, nil, func(f *afc.Client) error { return f.Remove(c.remote) })
}

// release removes the copy no install will take.
func (s *stager) release() {
	c := s.next
	s.next, s.off = nil, true
	if c == nil {
		return
	}
	gone := make(chan struct{})
	go func() { defer close(gone); s.discard(c) }()
	select {
	case <-gone:
	case <-time.After(stagingReleaseIn):
		golog.Warn("a copy of the app is left on the phone: the next run removes it", "file", c.remote)
	}
}

// withFiles runs call on the phone's file service. Closing stop ends it.
func withFiles(device ios.DeviceEntry, stop <-chan struct{}, call func(*afc.Client) error) error {
	f, err := afc.New(device)
	if err != nil {
		return fmt.Errorf("cannot reach the iPhone's files: %w", err)
	}
	var once sync.Once
	shut := func() { once.Do(func() { _ = f.Close() }) }
	ended := make(chan struct{})
	defer close(ended)
	go func() {
		select {
		case <-stop:
			shut()
		case <-ended:
		}
	}()
	return bounded(func() error { return call(f) }, shut)
}

// installFrom has the phone install a copy already on it.
func installFrom(device ios.DeviceEntry, remote string) error {
	conn, err := ios.ConnectToService(device, "com.apple.mobile.installation_proxy")
	if err != nil {
		return fmt.Errorf("cannot reach the iPhone's install service: %w", err)
	}
	return bounded(func() error {
		codec := ios.NewPlistCodec()
		msg, err := codec.Encode(map[string]any{
			"Command": "Install", "PackagePath": remote,
			"ClientOptions": map[string]any{"PackageType": "Developer"},
		})
		if err != nil {
			return err
		}
		if err := conn.Send(msg); err != nil {
			return err
		}
		for {
			raw, err := codec.Decode(conn.Reader())
			if err != nil {
				return err
			}
			m, err := ios.ParsePlist(raw)
			if err != nil {
				return err
			}
			if done, err := progress(m); done || err != nil {
				return err
			}
		}
	}, func() { _ = conn.Close() })
}

// progress reads one message about an install.
func progress(m map[string]any) (done bool, err error) {
	if e, bad := m["Error"]; bad {
		if d, ok := m["ErrorDescription"]; ok {
			return false, fmt.Errorf("%v: %v", e, d)
		}
		return false, fmt.Errorf("%v", e)
	}
	return m["Status"] == "Complete", nil
}

func plainInstall(device ios.DeviceEntry, file string) error {
	// go-ios names a folder's files by what follows the folder's path, and only finds it there when
	// it is written the plain way: not for ./My.app or My.app/.
	file, err := filepath.Abs(file)
	if err != nil {
		return err
	}
	c, err := zipconduit.New(device)
	if err != nil {
		return fmt.Errorf("cannot reach the iPhone's install service: %w", err)
	}
	return bounded(func() error { return c.SendFile(file) }, func() { _ = c.Close() })
}

// bounded runs call for installTimeout at most, then closes what it waits on, which ends it.
func bounded(call func() error, shut func()) error {
	var once sync.Once
	end := func() { once.Do(shut) }
	defer end()
	done := make(chan error, 1)
	go func() { done <- call() }()
	select {
	case err := <-done:
		return err
	case <-time.After(installTimeout):
		end()
		return fmt.Errorf("the iPhone did not finish within %v", installTimeout)
	}
}
