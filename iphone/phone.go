package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/danielpaulus/go-ios/ios"
	"github.com/danielpaulus/go-ios/ios/diagnostics"
	"github.com/danielpaulus/go-ios/ios/forward"
	"github.com/danielpaulus/go-ios/ios/golog"
	"github.com/danielpaulus/go-ios/ios/instruments"
	"github.com/danielpaulus/go-ios/ios/testmanagerd"
	"github.com/danielpaulus/go-ios/ios/tunnel"
)

// The port the helper listens on, on the phone's own loopback (usbmuxd carries it to this machine).
const phonePort = 7778

// phone is one iPhone for the time of a run.
type phone struct {
	udid   string
	number atomic.Int64    // its number on USB now, for the port carried to it
	usb    ios.DeviceEntry // services over USB (install, files)
	remote ios.DeviceEntry // services behind the developer tunnel (tests, processes)
	tun    tunnel.Tunnel
	log    io.Writer
	helper helperFile
	env    map[string]any // the helper's

	mu      sync.Mutex // one control command at a time
	apps    *instruments.ProcessControl
	staged  *stager
	where   *instruments.LocationSimulationService
	at      *place             // the last one set, for a tunnel opened again
	refused atomic.Bool        // iOS refused the helper's start, which is made again
	stop    context.CancelFunc // ends the helper's test
	stopped chan struct{}      // closed once it has ended
}

// onUSB finds the iPhone on its cable. One that is on the same Wi-Fi as well is listed twice.
func onUSB(udid string) (ios.DeviceEntry, error) {
	all, err := ios.ListDevices()
	if err != nil {
		return ios.DeviceEntry{}, fmt.Errorf("cannot ask for iPhones on USB (is usbmuxd running?): %w", err)
	}
	for _, d := range wired(all.DeviceList) {
		if d.Properties.SerialNumber == udid {
			return d, nil
		}
	}
	return ios.DeviceEntry{}, fmt.Errorf("iPhone %s is not on USB", udid)
}

// wired leaves out the iPhones known only over Wi-Fi: a tunnel needs USB.
func wired(all []ios.DeviceEntry) []ios.DeviceEntry {
	return slices.DeleteFunc(slices.Clone(all), func(d ios.DeviceEntry) bool { return d.Properties.ConnectionType == "Network" })
}

// connect opens the phone's developer tunnel, in this process and without root.
func connect(udid string, log io.Writer) (*phone, error) {
	device, err := onUSB(udid)
	if err != nil {
		return nil, err
	}
	version, err := ios.GetProductVersion(device)
	if err != nil {
		return nil, fmt.Errorf("iPhone %s does not answer: unlock it and tap Trust for this computer: %w", udid, err)
	}
	if version.Major() < 17 || (version.Major() == 17 && version.Minor() < 4) {
		return nil, fmt.Errorf("iPhone %s has iOS %s: 17.4 or later is needed", udid, version)
	}
	p := &phone{udid: udid, log: log}
	return p, p.open()
}

// open opens the developer tunnel: at the start, and again for a helper that was lost, as a phone
// that was off the cable for a moment has lost its tunnel too.
func (p *phone) open() error {
	p.shut()
	device, err := onUSB(p.udid) // a phone plugged in again has another number on USB
	if err != nil {
		return err
	}
	port, err := freePort()
	if err != nil {
		return err
	}
	tun, err := tunnel.ConnectUserSpaceTunnelLockdown(device, port)
	if err != nil {
		return fmt.Errorf("cannot open the developer tunnel to iPhone %s (is Developer Mode on?): %w", p.udid, err)
	}
	remote := device
	remote.UserspaceTUN, remote.UserspaceTUNHost, remote.UserspaceTUNPort = true, "127.0.0.1", port
	rsd, err := ios.NewWithAddrPortDevice(tun.Address, tun.RsdPort, remote)
	if err != nil {
		_ = tun.Close()
		return fmt.Errorf("the developer tunnel to iPhone %s does not answer: %w", p.udid, err)
	}
	services, err := rsd.Handshake()
	_ = rsd.Close()
	if err != nil {
		_ = tun.Close()
		return fmt.Errorf("the developer tunnel to iPhone %s lists no services: %w", p.udid, err)
	}
	remote.Address, remote.Rsd = tun.Address, services
	p.tun, p.remote = tun, remote
	p.number.Store(int64(device.DeviceID))
	p.usb = device
	if p.staged != nil {
		p.staged.device = device
	}
	if p.at != nil { // shut took it back
		return p.setLocation(*p.at)
	}
	return nil
}

// How long a restart may take: the phone is gone from USB within seconds and back in about a minute, and
// its developer services come a little later.
const (
	rebootGone = time.Minute
	rebootBack = 4 * time.Minute
	testServer = "com.apple.dt.testmanagerd.remote" // comes with the developer disk image
)

// reboot restarts the phone and the helper on it.
func (p *phone) reboot() error {
	p.stopHelper()
	p.shut()
	if err := diagnostics.Reboot(p.usb); err != nil {
		return fmt.Errorf("cannot restart iPhone %s: %w", p.udid, err)
	}
	there := func() bool { _, err := onUSB(p.udid); return err == nil }
	if !within(rebootGone, 500*time.Millisecond, func() bool { return !there() }) {
		return fmt.Errorf("iPhone %s was told to restart and did not", p.udid)
	}
	var err error
	if !within(rebootBack, 3*time.Second, func() bool {
		if err = p.open(); err == nil && p.remote.Rsd.GetPort(testServer) == 0 {
			err = errors.New("its developer disk image is not mounted: open the iPhone once in Xcode, or run `ios image auto` from go-ios")
		}
		return err == nil
	}) {
		return fmt.Errorf("iPhone %s cannot be used after its restart: %w", p.udid, err)
	}
	p.startHelper()
	return nil
}

// within asks until the answer is yes, for so long.
func within(limit, pause time.Duration, yes func() bool) bool {
	for end := time.Now().Add(limit); ; time.Sleep(pause) {
		if yes() {
			return true
		}
		if time.Now().After(end) {
			return false
		}
	}
}

// shut closes the tunnel and what goes through it.
func (p *phone) shut() {
	if p.where != nil {
		_ = p.where.StopSimulateLocation()
		p.where.Close()
		p.where = nil
	}
	if p.apps != nil {
		_ = p.apps.Close()
		p.apps = nil
	}
	if p.tun.Address != "" {
		_ = p.tun.Close()
		p.tun = tunnel.Tunnel{}
	}
}

// onlyRun makes this the one run on the phone: another's helper would end this one's. The lock goes
// with the process, however it ends.
func onlyRun(udid string) error {
	dir, err := stateDir()
	if err != nil {
		return err
	}
	f, err := os.OpenFile(filepath.Join(dir, "iphone-"+udid+".lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	// Kept open, and so locked, until the process ends.
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		_ = f.Close()
		return fmt.Errorf("another speedrun run is using iPhone %s", udid)
	}
	held = append(held, f)
	return nil
}

var held []*os.File

func freePort() (int, error) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port, nil
}

// startHelper runs the helper's one test, which serves until it is stopped. It returns at once: the
// run asks the helper itself whether it answers (PING).
func (p *phone) startHelper() {
	ctx, cancel := context.WithCancel(context.Background())
	stopped := make(chan struct{})
	p.stop, p.stopped = cancel, stopped
	listener := testmanagerd.NewTestListener(p.log, p.log, os.TempDir())
	go func() {
		defer close(stopped)
		err := untilVerified(ctx, verifyWait, verifyPause, func() error {
			p.refused.Store(false)
			_, err := testmanagerd.RunTestWithConfig(ctx, testmanagerd.TestConfig{
				BundleId:           p.helper.bundle,
				TestRunnerBundleId: p.helper.bundle,
				XctestConfigName:   p.helper.xctest,
				Env:                p.env,
				Device:             p.remote,
				Listener:           listener,
			})
			if err != nil && ctx.Err() == nil {
				err = withReason(err, func() error { return p.tryStart(p.helper.bundle) })
			}
			p.refused.Store(refusal(err))
			return err
		})
		if err != nil {
			golog.Error("the helper's test ended", "error", err)
		}
	}()
}

// A development build is refused while the phone cannot ask Apple about it, in the same words as one
// it will never take. So a refused helper is started again for a while. (The app under test is
// speedrun's own to start again: it sees the alert iOS leaves.)
const (
	verifyWait  = 2 * time.Minute
	verifyPause = 3 * time.Second
)

// withReason adds what iOS says when a start was refused. go-ios starts the helper through a service
// whose answer it reads for a process id only: of a refusal it says that there was none. The service the
// app is started with gives the reason, so the helper's app is started with it once, on its own.
func withReason(err error, try func() error) error {
	if !strings.Contains(err.Error(), "could not get pid") {
		return err
	}
	if why := try(); why != nil {
		return fmt.Errorf("%w: %w", err, why)
	}
	return fmt.Errorf("%w: %w", err, errStartsNow)
}

// errStartsNow: iOS started on the second asking what it had just refused.
var errStartsNow = errors.New("iOS starts the helper's app on its own")

// tryStart starts an app on a connection of its own and ends it at once: nil when iOS starts it.
func (p *phone) tryStart(bundle string) error {
	c, err := instruments.NewProcessControl(p.remote)
	if err != nil {
		return err
	}
	defer c.Close()
	pid, err := c.StartProcess(bundle, map[string]any{}, []any{}, map[string]any{"StartSuspendedKey": uint64(1), "KillExisting": uint64(1)})
	if err != nil {
		return err
	}
	return c.KillProcess(pid)
}

// refusal: iOS would not start an app because of who signed it. Not because the phone is locked: that
// is refused in the same general words (RequestDenied), and waiting does not help.
func refusal(err error) bool {
	if err == nil {
		return false
	}
	s := err.Error()
	if strings.Contains(s, "reason: Locked") || strings.Contains(s, "unlocked") {
		return false
	}
	for _, words := range []string{"explicitly trusted", "RequestDenied", "reason: Security", "invalid code signature"} {
		if strings.Contains(s, words) {
			return true
		}
	}
	return false
}

func untilVerified(ctx context.Context, wait, pause time.Duration, start func() error) error {
	again := 3 // starts for errStartsNow: a helper that fails for another reason is not started for ever
	for end := time.Now().Add(wait); ; {
		err := start()
		if errors.Is(err, errStartsNow) && again > 0 {
			again--
			continue
		}
		if !refusal(err) || time.Now().After(end) {
			return err
		}
		golog.Warn("iOS refused the helper, starting it again", "error", err)
		select {
		case <-ctx.Done():
			return err
		case <-time.After(pause):
		}
	}
}

// helperEnded says why the helper is not running, "" while it is.
func (p *phone) helperEnded() bool {
	select {
	case <-p.stopped:
		return true
	default:
		return false
	}
}

func (p *phone) stopHelper() {
	if p.stop == nil {
		return
	}
	p.stop()
	select {
	case <-p.stopped:
	case <-time.After(5 * time.Second):
		golog.Warn("the helper's test did not end within 5 s")
	}
	p.stop = nil
}

func (p *phone) processes() (*instruments.ProcessControl, error) {
	if p.apps == nil {
		c, err := instruments.NewProcessControl(p.remote)
		if err != nil {
			return nil, explain(err)
		}
		p.apps = c
	}
	return p.apps, nil
}

// launch starts the app, ending the one running first when asked. It returns once iOS has started
// the process, as `simctl launch` does.
func (p *phone) launch(bundle string, args []string, env map[string]string, kill bool) error {
	list := make([]any, len(args))
	for i, a := range args {
		list[i] = a
	}
	vars := map[string]any{}
	for k, v := range env {
		vars[k] = v
	}
	options := map[string]any{"StartSuspendedKey": uint64(0), "KillExisting": uint64(0)}
	if kill {
		options["KillExisting"] = uint64(1)
	}
	var err error
	// A connection of its own for each start: iOS takes 2 s longer for the next one on a connection
	// that has started an app. And once more should it fail.
	for attempt := 0; attempt < 2; attempt++ {
		if p.apps != nil {
			_ = p.apps.Close()
			p.apps = nil
		}
		var c *instruments.ProcessControl
		if c, err = p.processes(); err != nil {
			return err
		}
		if _, err = c.StartProcess(bundle, vars, list, options); err == nil {
			return nil
		}
	}
	return explain(err)
}

// terminate ends the app, if it runs. Its process is looked for each time: one launched here can have
// gone since, and a link or iOS itself can have started another.
func (p *phone) terminate(bundle string) error {
	app, err := installed(p.usb, bundle)
	if err != nil || app == nil {
		return err
	}
	info, err := instruments.NewDeviceInfoService(p.remote)
	if err != nil {
		return explain(err)
	}
	defer info.Close()
	// iOS gave a link opened 10 ms after the kill to the app that was going, and it was lost: this
	// returns once the process is not there any more.
	var killed uint64
	for end := time.Now().Add(goneTimeout); time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
		running, err := info.ProcessList()
		if err != nil {
			return err
		}
		pid := pidOf(running, app.Path(), app.CFBundleExecutable())
		if pid == 0 {
			return nil
		}
		if pid == killed {
			continue
		}
		c, err := p.processes()
		if err != nil {
			return err
		}
		if err := c.KillProcess(pid); err != nil {
			_ = c.Close()
			p.apps = nil
			return explain(err)
		}
		killed = pid
	}
	return fmt.Errorf("iOS did not end %s within %v", bundle, goneTimeout)
}

const goneTimeout = 5 * time.Second

// pidOf finds the app's own process, not one of its extensions. 0: it does not run.
func pidOf(running []instruments.ProcessInfo, folder, executable string) uint64 {
	want := strings.TrimPrefix(folder, "/private") + "/" + executable
	for _, r := range running {
		if strings.TrimPrefix(r.RealAppName, "/private") == want {
			return r.Pid
		}
	}
	return 0
}

// place is where a flow said the phone is.
type place struct{ lat, lon float64 }

// setLocation makes the phone believe it is somewhere, until close. Once more on a connection of its
// own should it fail: the one before can have been lost since.
func (p *phone) setLocation(at place) error {
	p.at = &at
	var err error
	for attempt := 0; attempt < 2; attempt++ {
		if p.where == nil {
			s, e := instruments.NewLocationSimulationService(p.remote)
			if e != nil {
				return explain(e)
			}
			p.where = s
		}
		if err = p.where.StartSimulateLocation(at.lat, at.lon); err == nil {
			return nil
		}
		p.where.Close()
		p.where = nil
	}
	return explain(err)
}

// close leaves the phone as it was: no helper running, no place made up, no copy of the app waiting.
func (p *phone) close() {
	p.stopHelper()
	if p.staged != nil {
		p.staged.release()
	}
	p.shut()
}

// explain adds what to do about the errors a new phone or a new computer meets first.
func explain(err error) error {
	if err == nil {
		return nil
	}
	s := err.Error()
	switch {
	case strings.Contains(s, "not available in RSD"), strings.Contains(s, "developer image"), strings.Contains(s, "InvalidService"):
		return fmt.Errorf("%w\nThe iPhone has no developer disk image mounted: open it once in Xcode (Window, Devices), or run `ios image auto` from go-ios. A restart of the phone unmounts it", err)
	case strings.Contains(s, "reason: Locked"), strings.Contains(s, "could not be, unlocked"):
		return fmt.Errorf("%w\nThe iPhone is locked: unlock it, and take its passcode off for runs nobody watches", err)
	case refusal(err):
		return fmt.Errorf("%w\nThe iPhone does not trust who signed the app: Settings > General > VPN & Device Management, or the iPhone is offline and cannot ask Apple", err)
	}
	return err
}

// carry takes connections on a local port to the phone's port, over USB. Only this machine's own
// programs reach it, and the helper asks each for the run's token.
func (p *phone) carry(port uint16) (net.Listener, error) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			if t, ok := c.(*net.TCPConn); ok {
				_ = t.SetNoDelay(true)
			}
			go func() {
				if err := forward.StartNewProxyConnection(context.Background(), c, int(p.number.Load()), port); err != nil {
					golog.Debug("no connection to the helper yet", "error", err)
				}
			}()
		}
	}()
	return l, nil
}
