package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path"
	"strings"
	"sync"
	"time"

	"github.com/danielpaulus/go-ios/ios"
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
	usb    ios.DeviceEntry // services over USB (install, files)
	remote ios.DeviceEntry // services behind the developer tunnel (tests, processes)
	tun    tunnel.Tunnel
	log    io.Writer
	helper helperFile
	env    map[string]any // the helper's

	mu      sync.Mutex // one control command at a time
	apps    *instruments.ProcessControl
	pids    map[string]uint64 // of the apps launched here
	staged  *stager
	where   *instruments.LocationSimulationService
	stop    context.CancelFunc // ends the helper's test
	stopped chan struct{}      // closed once it has ended
}

// connect opens the phone's developer tunnel, in this process and without root.
func connect(udid string, log io.Writer) (*phone, error) {
	if udid == "" {
		return nil, errors.New("name the iPhone with --udid")
	}
	device, err := ios.GetDevice(udid)
	if err != nil {
		return nil, fmt.Errorf("iPhone %s is not on USB: %w", udid, err)
	}
	version, err := ios.GetProductVersion(device)
	if err != nil {
		return nil, fmt.Errorf("iPhone %s does not answer: unlock it and tap Trust for this computer: %w", udid, err)
	}
	if version.Major() < 17 || (version.Major() == 17 && version.Minor() < 4) {
		return nil, fmt.Errorf("iPhone %s has iOS %s: 17.4 or later is needed", udid, version)
	}
	port, err := freePort()
	if err != nil {
		return nil, err
	}
	tun, err := tunnel.ConnectUserSpaceTunnelLockdown(device, port)
	if err != nil {
		return nil, fmt.Errorf("cannot open the developer tunnel to iPhone %s (is Developer Mode on?): %w", udid, err)
	}
	p := &phone{usb: device, tun: tun, log: log, pids: map[string]uint64{}}
	remote := device
	remote.UserspaceTUN, remote.UserspaceTUNHost, remote.UserspaceTUNPort = true, "127.0.0.1", port
	rsd, err := ios.NewWithAddrPortDevice(tun.Address, tun.RsdPort, remote)
	if err != nil {
		_ = tun.Close()
		return nil, fmt.Errorf("the developer tunnel to iPhone %s does not answer: %w", udid, err)
	}
	services, err := rsd.Handshake()
	_ = rsd.Close()
	if err != nil {
		_ = tun.Close()
		return nil, fmt.Errorf("the developer tunnel to iPhone %s lists no services: %w", udid, err)
	}
	remote.Address, remote.Rsd = tun.Address, services
	p.remote = remote
	return p, nil
}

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
		_, err := testmanagerd.RunTestWithConfig(ctx, testmanagerd.TestConfig{
			BundleId:           p.helper.bundle,
			TestRunnerBundleId: p.helper.bundle,
			XctestConfigName:   p.helper.xctest,
			Env:                p.env,
			Device:             p.remote,
			Listener:           listener,
		})
		if err != nil {
			golog.Error("the helper's test ended", "error", err)
		}
	}()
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
func (p *phone) launch(bundle string, args []string, env map[string]string, kill bool) (uint64, error) {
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
	// A connection the phone closed meanwhile (an install restarts services) is made again, once.
	for attempt := 0; attempt < 2; attempt++ {
		var c *instruments.ProcessControl
		if c, err = p.processes(); err != nil {
			return 0, err
		}
		var pid uint64
		if pid, err = c.StartProcess(bundle, vars, list, options); err == nil {
			p.pids[bundle] = pid
			return pid, nil
		}
		_ = c.Close()
		p.apps = nil
	}
	return 0, explain(err)
}

// terminate ends the app, if it runs.
func (p *phone) terminate(bundle string) error {
	pid, known := p.pids[bundle]
	delete(p.pids, bundle)
	if !known {
		var err error
		if pid, err = p.findPid(bundle); err != nil || pid == 0 {
			return err
		}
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
	return nil
}

// findPid looks for an app this run did not launch. 0: it does not run.
func (p *phone) findPid(bundle string) (uint64, error) {
	app, err := installed(p.usb, bundle)
	if err != nil || app == nil {
		return 0, err
	}
	info, err := instruments.NewDeviceInfoService(p.remote)
	if err != nil {
		return 0, explain(err)
	}
	defer info.Close()
	running, err := info.ProcessList()
	if err != nil {
		return 0, err
	}
	for _, r := range running {
		if r.RealAppName != "" && strings.HasPrefix(strings.TrimPrefix(r.RealAppName, "/private"), strings.TrimPrefix(app.Path(), "/private")+"/") &&
			path.Base(r.RealAppName) == app.CFBundleExecutable() {
			return r.Pid, nil
		}
	}
	return 0, nil
}

// setLocation makes the phone believe it is somewhere, until close.
func (p *phone) setLocation(lat, lon float64) error {
	if p.where == nil {
		s, err := instruments.NewLocationSimulationService(p.remote)
		if err != nil {
			return explain(err)
		}
		p.where = s
	}
	return p.where.StartSimulateLocation(lat, lon)
}

// close leaves the phone as it was: no helper running, no place made up, no copy of the app waiting.
func (p *phone) close() {
	if p.where != nil {
		_ = p.where.StopSimulateLocation()
		p.where.Close()
	}
	p.stopHelper()
	if p.staged != nil {
		p.staged.release()
	}
	if p.apps != nil {
		_ = p.apps.Close()
	}
	if p.tun.Address != "" {
		_ = p.tun.Close()
	}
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
	case strings.Contains(s, "not been explicitly trusted"), strings.Contains(s, "RequestDenied"), strings.Contains(s, "invalid code signature"):
		return fmt.Errorf("%w\nThe iPhone does not trust who signed the app: Settings > General > VPN & Device Management, or the iPhone is offline and cannot ask Apple", err)
	}
	return err
}

// carry takes connections on a local port to the phone's port, over USB. Only this machine's own
// programs reach it, and the helper asks each for the run's token.
func carry(device ios.DeviceEntry, port uint16) (net.Listener, error) {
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
				if err := forward.StartNewProxyConnection(context.Background(), c, device.DeviceID, port); err != nil {
					golog.Debug("no connection to the helper yet", "error", err)
				}
			}()
		}
	}()
	return l, nil
}
