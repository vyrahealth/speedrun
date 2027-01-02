package main

import (
	"crypto/subtle"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"time"

	"github.com/danielpaulus/go-ios/ios"
)

// The commands speedrun sends. A connection starts with the run's token; then each request and each
// answer is a u32 length (big-endian) and that much JSON. Requests are answered in order.
type request struct {
	Op     string            `json:"op"`
	Bundle string            `json:"bundle"`
	Args   []string          `json:"args"`
	Env    map[string]string `json:"env"`
	Kill   bool              `json:"kill"`
	App    string            `json:"app"`
	Lat    float64           `json:"lat"`
	Lon    float64           `json:"lon"`
}

type reply struct {
	Error   string `json:"error"`
	Staged  bool   `json:"staged"`  // clear: the app was already on the phone
	Ended   bool   `json:"ended"`   // helper: its test is not running any more
	Refused bool   `json:"refused"` // helper: iOS refused its last start
	ID      string `json:"id"`      // app: the file's app id
	Flutter bool   `json:"flutter"` // app
	Found   bool   `json:"found"`   // installed
}

const (
	tokenLength = 32
	tokenWait   = 5 * time.Second
	requestMax  = 1 << 20
)

func serve(udid, helper, token string, log io.Writer) error {
	if len(token) != tokenLength {
		return fmt.Errorf("SPEEDRUN_TOKEN must have %d characters", tokenLength)
	}
	h, err := readHelper(helper)
	if err != nil {
		return err
	}
	if err := h.matches(agentSource); err != nil {
		return err
	}
	if udid == "" {
		return errors.New("name the iPhone with --udid")
	}
	if err := onlyRun(udid); err != nil {
		return err
	}
	p, err := connect(udid, log)
	if err != nil {
		return err
	}
	defer p.close()
	p.helper = h
	values, err := ios.GetValues(p.usb)
	if err != nil {
		return err
	}
	if _, err := putHelper(p.usb, h); err != nil {
		return err
	}
	p.staged = &stager{device: p.usb}
	p.env = map[string]any{
		"SPEEDRUN_PORT": fmt.Sprint(phonePort), "SPEEDRUN_TOKEN": token, "SPEEDRUN_BUILD": h.sum[:16],
		"SPEEDRUN_UDID": udid, "SPEEDRUN_MODEL": values.Value.ProductType,
	}
	p.startHelper()

	agent, err := p.carry(phonePort)
	if err != nil {
		return err
	}
	defer agent.Close()
	control, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer control.Close()
	go func() {
		for {
			c, err := control.Accept()
			if err != nil {
				return
			}
			go p.talk(c, token)
		}
	}()
	answer(map[string]any{
		"agent": agent.Addr().(*net.TCPAddr).Port, "control": control.Addr().(*net.TCPAddr).Port,
		"name": fmt.Sprintf("%s - iOS %s - %s", values.Value.ProductType, values.Value.ProductVersion, udid),
	})
	_, _ = io.Copy(io.Discard, os.Stdin) // until the run ends
	p.mu.Lock()                          // after the command being done, if any
	return nil
}

func (p *phone) talk(c net.Conn, token string) {
	defer c.Close()
	_ = c.SetReadDeadline(time.Now().Add(tokenWait))
	got := make([]byte, tokenLength)
	if _, err := io.ReadFull(c, got); err != nil || subtle.ConstantTimeCompare(got, []byte(token)) != 1 {
		return
	}
	_ = c.SetReadDeadline(time.Time{})
	for {
		r, err := readRequest(c)
		if err != nil {
			return
		}
		p.mu.Lock()
		a := p.do(r)
		p.mu.Unlock()
		if writeReply(c, a) != nil {
			return
		}
	}
}

func readRequest(r io.Reader) (request, error) {
	var q request
	var head [4]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return q, err
	}
	n := binary.BigEndian.Uint32(head[:])
	if n > requestMax {
		return q, errors.New("request too long")
	}
	b := make([]byte, n)
	if _, err := io.ReadFull(r, b); err != nil {
		return q, err
	}
	return q, json.Unmarshal(b, &q)
}

func writeReply(w io.Writer, a reply) error {
	b, err := json.Marshal(a)
	if err != nil {
		return err
	}
	_, err = w.Write(append(binary.BigEndian.AppendUint32(nil, uint32(len(b))), b...))
	return err
}

func (p *phone) do(q request) (a reply) {
	var err error
	switch q.Op {
	case "launch":
		err = p.launch(q.Bundle, q.Args, q.Env, q.Kill)
	case "terminate":
		err = p.terminate(q.Bundle)
	case "ready": // the app a flow will clear: a copy goes ahead
		p.staged.ready(q.App)
	case "clear":
		// The app is removed with everything it kept, then installed again. The keychain stays: iOS
		// keeps an app's entries through both.
		a.Staged, err = p.staged.install(q.App, func() error { return uninstall(p.usb, q.Bundle) })
	case "app":
		a.ID, a.Flutter, err = readApp(q.App)
	case "installed":
		app, e := installed(p.usb, q.Bundle)
		a.Found, err = app != nil, e
	case "location":
		err = p.setLocation(place{q.Lat, q.Lon})
	case "helper":
		a.Ended, a.Refused = p.helperEnded(), p.refused.Load()
	case "reboot":
		err = p.reboot()
	case "restart":
		p.stopHelper()
		if err = p.open(); err == nil {
			p.startHelper()
		}
	default:
		err = fmt.Errorf("unknown command %q", q.Op)
	}
	if err != nil {
		a.Error = err.Error()
	}
	return a
}
