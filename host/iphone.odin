// Fork: real iPhones. A simulator is driven with `xcrun simctl` and by editing its files; a phone
// has neither. What they do is done here by the bridge (iphone/, a program of its own built on
// go-ios): it opens the phone's developer tunnel, installs and starts the agent, carries its port
// over USB, and launches, stops and reinstalls apps. It runs on Linux and macOS, so flows need no
// Mac. The agent is the simulators' (agent/ios), signed once on a Mac for the user's own team
// (agent/ios/build-iphone.sh).
// What a phone cannot do is said, never left out quietly: iphone_cannot.
package speedrun

import "base:runtime"
import "core:encoding/endian"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

IPHONE_BRIDGE :: "speedrun-iphone" // next to this program, else on PATH; SPEEDRUN_IPHONE_BRIDGE names another
IPHONE_START_TIMEOUT :: 4 * time.Minute // the helper's first install included
IPHONE_ANSWER_TIMEOUT :: 60 * time.Second // the helper, once started
IPHONE_STOP_TIMEOUT :: 20 * time.Second

// --iphone-helper / SPEEDRUN_IPHONE_HELPER: the agent's file, signed for a team.
iphone_helper: string
// --app-file / SPEEDRUN_APP_FILE: the app under test, for clearState (its .ipa or .app).
iphone_app_file: string
// Whether the phone may be restarted when iOS no longer lets its screen be read (--restart-phone).
iphone_may_restart: bool

Iphone :: struct {
	bridge:   os.Process,
	running:  bool,
	lifeline: ^os.File, // the bridge's stdin: it ends when this closes, so with this process, however that ends
	control:  Conn, // commands (iphone/control.go)
	log:      string, // the bridge's and the agent's log
	app_id:   string, // iphone_app_file's
	flutter:  bool, // and whether it is a Flutter app
	app_read: bool,
	cannot:   map[string]int, // what the phone could not do, and how often (on the heap)
	notices:  int, // "Unable to Verify App" alerts closed
	left_over: int, // alerts from before a flow closed (iphone_left_over)
	refused:  int, // starts of an app that iOS refused over that, however they ended
	not_run:  int, // and those of them that it refused to the end
	blind:    bool, // iOS lets nobody read an app's screen, and nothing tried helped (iphone_sees)
	blind_why: string, // what came of the restart (on the heap)
	restarts: int, // and restarts of the phone
	seen:     bool, // an app's screen was read since the last of those
}

@(private = "file")
Iphone_Request :: struct {
	op:     string `json:"op"`,
	bundle: string `json:"bundle,omitempty"`,
	args:   []string `json:"args,omitempty"`,
	env:    map[string]string `json:"env,omitempty"`,
	kill:   bool `json:"kill,omitempty"`,
	app:    string `json:"app,omitempty"`,
	lat:    f64 `json:"lat,omitempty"`,
	lon:    f64 `json:"lon,omitempty"`,
}

@(private = "file")
Iphone_Reply :: struct {
	error:   string,
	staged:  bool,
	ended:   bool,
	refused: bool,
	id:      string,
	flutter: bool,
	found:   bool,
}

// ---- finding one --------------------------------------------------------------------------------

// A real device's id, by its shape: 8 hex digits, a dash and 16 more, or 40 of an older one. A
// simulator's is a UUID.
iphone_id :: proc(s: string) -> bool {
	dash := len(s) == 25
	if !dash && len(s) != 40 do return false
	for c, i in transmute([]u8)s {
		if dash && i == 8 {
			if c != '-' do return false
			continue
		}
		switch c {
		case '0' ..= '9', 'a' ..= 'f', 'A' ..= 'F':
		case: return false
		}
	}
	return true
}

// The iPhones on USB (temp allocator). None when the bridge is not there: err says so.
iphones :: proc() -> (found: []Simulator, err: string) {
	bridge, berr := iphone_bridge()
	if berr != "" do return nil, berr
	state, out, stderr, perr := os.process_exec({command = {bridge, "list"}}, context.temp_allocator)
	if perr != nil do return nil, fmt.tprintf("could not run %s: %v", bridge, perr)
	if !state.exited || state.exit_code != 0 do return nil, strings.trim_space(string(stderr))
	list := make([dynamic]Simulator, context.temp_allocator)
	for line in strings.split_lines(string(out), context.temp_allocator) {
		f := strings.split(line, "\t", context.temp_allocator)
		if len(f) < 4 do continue
		append(&list, Simulator{udid = f[0], name = simulator_description(f[1], fmt.tprintf("iOS %s", f[2]) if f[2] != "" else "", f[0])})
	}
	return list[:], ""
}

@(private = "file")
iphone_bridge :: proc() -> (path, err: string) {
	if p := os.get_env("SPEEDRUN_IPHONE_BRIDGE", context.temp_allocator); p != "" do return p, ""
	if exe, e := os.get_executable_path(context.temp_allocator); e == nil {
		p := fmt.tprintf("%s/%s", filepath.dir(exe), IPHONE_BRIDGE)
		if os.exists(p) do return p, ""
	}
	for dir in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
		p := fmt.tprintf("%s/%s", dir, IPHONE_BRIDGE)
		if dir != "" && os.exists(p) do return p, ""
	}
	return "", fmt.tprintf("A real iPhone needs %s next to speedrun (build.sh makes it with Go installed).", IPHONE_BRIDGE)
}

// The one to use: `device`, or the only one on USB.
iphone_select :: proc(d: ^Device, device: string) -> string {
	list, err := iphones()
	if err != "" do return err
	pick := -1
	for p, i in list do if p.udid == device || (device == "" && len(list) == 1) do pick = i
	if pick < 0 {
		if device != "" do return fmt.tprintf("iPhone %s is not on USB (%s list).", device, IPHONE_BRIDGE)
		if len(list) == 0 do return "No booted iOS simulator and no iPhone on USB."
		names := make([dynamic]string, context.temp_allocator)
		for p in list do append(&names, p.name)
		return fmt.tprintf("Several iPhones are on USB: pick one with --device <id>:\n  %s", strings.join(names[:], "\n  ", context.temp_allocator))
	}
	d.platform = .IOS
	d.udid, d.name = strings.clone(list[pick].udid), strings.clone(list[pick].name)
	d.iphone = new(Iphone, runtime.heap_allocator())
	iphone_chosen = true
	return ""
}

// This run drives a real iPhone (animations_for: apps keep their own animation speed there).
iphone_chosen: bool

// ---- starting and stopping -----------------------------------------------------------------------

iphone_start :: proc(d: ^Device) -> string {
	p := d.iphone
	bridge, berr := iphone_bridge()
	if berr != "" do return berr
	if iphone_helper == "" do iphone_helper = strings.clone(os.get_env("SPEEDRUN_IPHONE_HELPER", context.temp_allocator))
	if iphone_app_file == "" do iphone_app_file = strings.clone(os.get_env("SPEEDRUN_APP_FILE", context.temp_allocator))
	for file in ([]string{iphone_helper, iphone_app_file}) do if file != "" && !os.exists(file) do return fmt.tprintf("%s does not exist.", file)

	tmp, _ := os.temp_directory(context.temp_allocator)
	p.log = fmt.aprintf("%s/speedrun-iphone-%s.log", strings.trim_right(tmp, "/"), d.udid)
	if info, serr := os.stat(p.log, context.temp_allocator); serr == nil && info.size > 0 do _ = os.rename(p.log, iphone_prev_log(d))
	// Its one line of output goes to a file, polled, so that a start that hangs cannot block the run.
	out, oerr := os.create_temp_file("", "speedrun-iphone-*.json")
	if oerr != nil do return fmt.tprintf("could not create a temp file: %v", oerr)
	out_path := strings.clone(os.name(out), context.temp_allocator)
	defer {
		os.close(out)
		os.remove(out_path)
	}
	their_end, our_end, pipe_err := os.pipe()
	if pipe_err != nil do return fmt.tprintf("could not create a pipe: %v", pipe_err)

	token := new_agent_token(0)
	environ, _ := os.environ(context.temp_allocator)
	env := make([dynamic]string, 0, len(environ) + 1, context.temp_allocator)
	append(&env, ..environ)
	append(&env, fmt.tprintf("SPEEDRUN_TOKEN=%s", token))
	args := make([dynamic]string, context.temp_allocator)
	append(&args, bridge, "serve", "--udid", d.udid, "--log", p.log)
	if iphone_helper != "" do append(&args, "--helper", iphone_helper)
	proc_, perr := os.process_start({command = args[:], env = env[:], stdin = their_end, stdout = out})
	os.close(their_end)
	if perr != nil {
		os.close(our_end)
		return fmt.tprintf("could not run %s: %v", bridge, perr)
	}
	p.bridge, p.running, p.lifeline = proc_, true, our_end

	Ready :: struct {
		agent, control: int,
		name, error:    string,
	}
	ready: Ready
	start := time.tick_now()
	for {
		data, _ := os.read_entire_file(out_path, context.temp_allocator)
		if line := strings.trim_space(string(data)); strings.has_suffix(string(data), "\n") && json.unmarshal(transmute([]u8)line, &ready, allocator = context.temp_allocator) == nil do break
		if state, werr := os.process_wait(p.bridge, 0); werr == nil && state.exited {
			p.running = false
			return fmt.tprintf("%s stopped. The end of its log (%s):\n%s", IPHONE_BRIDGE, p.log, indent(iphone_log_end(p.log)))
		}
		if time.tick_since(start) > IPHONE_START_TIMEOUT {
			iphone_stop(d)
			return fmt.tprintf("The iPhone was not ready within %v. The end of the log (%s):\n%s", IPHONE_START_TIMEOUT, p.log, indent(iphone_log_end(p.log)))
		}
		time.sleep(20 * time.Millisecond)
	}
	if ready.error != "" {
		iphone_stop(d)
		return strings.clone(ready.error, context.temp_allocator)
	}
	d.port = ready.agent
	d.name = strings.clone(ready.name)
	agent_tokens[ready.agent], agent_tokens[ready.control] = token, token
	sock, ok := agent_dial(ready.control)
	if !ok {
		iphone_stop(d)
		return fmt.tprintf("could not reach %s.", IPHONE_BRIDGE)
	}
	p.control = Conn{sock = sock}
	if e := iphone_wait_agent(d); e != "" {
		iphone_stop(d)
		return e
	}
	// The first clearState finds a copy of the app on the phone.
	if iphone_app_file != "" {
		if _, e := iphone_ask(d, {op = "ready", app = iphone_app_file}); e != "" do fmt.eprintln(e)
	}
	return ""
}

// Until the agent on the phone answers.
@(private = "file")
iphone_wait_agent :: proc(d: ^Device) -> string {
	start := time.tick_now()
	refused := false
	for time.tick_since(start) < IPHONE_ANSWER_TIMEOUT {
		if answers_ping(d.port, AGENT_PING_TIMEOUT) do return ""
		r, e := iphone_ask(d, {op = "helper"})
		if r.refused { // the bridge starts it again, for so long as it says
			if !refused do fmt.println("iOS refused to start speedrun's helper: trying again, in case the iPhone cannot ask Apple about it just now")
			refused = true
			start = time.tick_now()
		}
		if e != "" || r.ended do break
		time.sleep(50 * time.Millisecond)
	}
	why := "" if !refused else " iOS refused it: the iPhone could not verify it with Apple, or does not trust who signed it (Settings > General > VPN & Device Management)."
	return fmt.tprintf("The agent did not start on the iPhone.%s The end of the log (%s):\n%s", why, d.iphone.log, indent(iphone_log_end(d.iphone.log)))
}

@(private = "file")
iphone_log_end :: proc(path: string) -> string {
	data, _ := os.read_entire_file(path, context.temp_allocator)
	return tail(string(data), 15)
}

iphone_prev_log :: proc(d: ^Device) -> string {
	return fmt.tprintf("%s.prev", d.iphone.log)
}

// device_restart's: the agent crashed or was killed; the bridge starts it again.
iphone_restart :: proc(d: ^Device) -> string {
	if _, e := iphone_ask(d, {op = "restart"}); e != "" do return e
	return iphone_wait_agent(d)
}

// Ends the bridge, which stops the agent and takes what it put on the phone away but for the agent's
// app. Safe to call twice, and from the signal handler: it frees nothing.
iphone_stop :: proc(d: ^Device) {
	p := d.iphone
	if p.control.sock != 0 {
		net.close(p.control.sock)
		p.control.sock = 0
	}
	if p.lifeline != nil {
		os.close(p.lifeline)
		p.lifeline = nil
	}
	if !p.running do return
	p.running = false
	if _, err := os.process_wait(p.bridge, IPHONE_STOP_TIMEOUT); err != nil {
		_ = os.process_kill(p.bridge)
		_, _ = os.process_wait(p.bridge)
	}
}

// ---- asking the bridge --------------------------------------------------------------------------

@(private = "file")
iphone_ask :: proc(d: ^Device, q: Iphone_Request) -> (a: Iphone_Reply, err: string) {
	LOST :: "speedrun's bridge to the iPhone is gone (is the cable in?)"
	p := d.iphone
	data, merr := json.marshal(q, {}, context.temp_allocator)
	if merr != nil do return {}, fmt.tprintf("%v", merr)
	head: [4]byte
	_ = endian.put_u32(head[:], .Big, u32(len(data)))
	c := &p.control
	if !send_all(c.sock, head[:]) || !send_all(c.sock, data) || !recv_all(c.sock, head[:]) do return {}, LOST
	n, _ := endian.get_u32(head[:], .Big)
	resize(&c.buf, int(n))
	if !recv_all(c.sock, c.buf[:]) do return {}, LOST
	if json.unmarshal(c.buf[:], &a, allocator = context.temp_allocator) != nil do return {}, LOST
	return a, a.error
}

// Said once as it happens, and counted for the end of the run (iphone_summary).
iphone_cannot :: proc(r: ^Runner, what: string) {
	p := r.dev.iphone
	if p.cannot == nil do p.cannot = make(map[string]int, 4, runtime.heap_allocator())
	note(r, "not possible on a real iPhone: %s", what)
	if what not_in p.cannot {
		p.cannot[strings.clone(what, runtime.heap_allocator())] = 1
		return
	}
	p.cannot[what] += 1
}

// After the flows: what the phone could not do, and how often.
iphone_summary :: proc(d: ^Device) {
	if d.iphone == nil do return
	for what, n in d.iphone.cannot do fmt.printf("Not done on the real iPhone, %d time%s: %s\n", n, "" if n == 1 else "s", what)
	if n := d.iphone.refused; n > 0 {
		end := "Started again until iOS let it." if d.iphone.not_run == 0 else fmt.tprintf("iOS refused %d of them to the end: count those flows as not run.", d.iphone.not_run)
		fmt.printf("\"Unable to Verify App\" at %d start%s: the iPhone could not verify the app with Apple, which is its connection to Apple and not a fault of the app. %s\n", n, "" if n == 1 else "s", end)
	}	if n := d.iphone.left_over; n > 0 {
		fmt.printf("Closed %d alert%s of iOS's that %s over the screen before a flow began (each is named in its flow's debug log).\n", n, "" if n == 1 else "s", "was" if n == 1 else "were")
	}

}

// ---- an app iOS cannot verify -----------------------------------------------------------------------

// The first start of a freshly installed development build asks Apple about it. While the phone cannot,
// iOS refuses the start at once and leaves an alert, "Unable to Verify App", with one button, Cancel:
// one for each start refused, over every app until it is closed. It goes by itself once Apple answers,
// after about 80 s where this was seen.
IPHONE_VERIFY_WAIT :: 2 * time.Minute // how long a start is made again
IPHONE_VERIFY_PAUSE :: 3 * time.Second // between two
@(private = "file")
IPHONE_ALERT_WAIT :: 3 * time.Second // how long after a refusal its alert can come

Iphone_Refused :: enum {
	No, // refused for another reason: the error stands
	Again, // start it again
	To_The_End,
}

// What to do about a start that failed: alert says whether the alert came, waited how long this start
// has been tried.
iphone_refused :: proc(alert: bool, waited: time.Duration) -> Iphone_Refused {
	if !alert do return .No
	return .Again if waited < IPHONE_VERIFY_WAIT else .To_The_End
}

// After a start that failed: looks for the alert and closes it (read_screen does, iphone_answer_alert).
// again: wait over, start once more. since: when this start was first made, zero before.
@(private = "file")
iphone_start_again :: proc(r: ^Runner, app: string, since: ^time.Tick) -> (again: bool, err: Err) {
	p := r.dev.iphone
	closed := p.notices
	for t := time.tick_now(); time.tick_since(t) < IPHONE_ALERT_WAIT; {
		if !read_screen(r) do return false, AGENT_LOST
		if p.notices > closed do break
		time.sleep(200 * time.Millisecond)
	}
	first := since^ == {}
	if first do since^ = time.tick_now()
	switch iphone_refused(p.notices > closed, time.tick_since(since^)) {
	case .No:
		return false, nil
	case .To_The_End:
		p.not_run += 1
		return false, fmt.aprintf("Not run: %s. iOS refused every start for %v.", iphone_unverified(app), IPHONE_VERIFY_WAIT, allocator = r.alloc)
	case .Again:
	}
	if first do p.refused += 1
	note(r, "%s: starting it again", iphone_unverified(app))
	r.warning = fmt.aprintf("%s: it was started again until iOS let it", iphone_unverified(app), allocator = r.alloc)
	time.sleep(IPHONE_VERIFY_PAUSE)
	return true, nil
}

@(private = "file")
iphone_unverified :: proc(app: string) -> string {
	return fmt.tprintf("the iPhone could not verify %s with Apple (\"Unable to Verify App\"), which is its connection to Apple and not a fault of the app", app)
}

// ---- the app --------------------------------------------------------------------------------------

KEYCHAIN_STAYS :: "clearKeychain. iOS gives no way to clear a phone's keychain from outside, and an app's entries outlive its removal: an app that keeps its sign-in there has to clear it itself on its first start"

// launchApp: as on a simulator (exec), clearState before the launch, which returns once the
// process is started.
iphone_launch :: proc(r: ^Runner, app: string, d: Launch_App, perms: []Env_Pair, args: []Launch_Arg) -> Err {
	if d.clear_keychain do iphone_cannot(r, KEYCHAIN_STAYS)
	t := time.tick_now()
	if d.clear_state {
		iphone_clear(r, app) or_return
		debug_step(r, "clear state", &t)
	}
	set_permissions(r, app, perms) or_return
	list := make([dynamic]string, context.temp_allocator)
	append(&list, ..ios_launch_arguments(args))
	env := make(map[string]string, 1, context.temp_allocator)
	if fast := ios_animation_arguments(args); len(fast) > 0 {
		append(&list, ..fast)
		env["FEATUREFLAGS_ENABLED"] = "UIKit/UIPreferences"
	}
	// Just reinstalled, the app is not running: asked to end it all the same, iOS took 2 s more.
	if animations == .Off do iphone_cannot(r, "--animations off. Reduce Motion is the phone's own setting: animations ran as with --animations fast")
	since: time.Tick
	for {
		if !op_mark(r.c) do return AGENT_LOST
		_, e := iphone_ask(r.dev, {op = "launch", bundle = app, args = list[:], env = env, kill = d.stop_app && !d.clear_state})
		if e == "" do break
		problem := fmt.aprintf("could not launch %s: %s", app, e, allocator = r.alloc)
		if again := iphone_start_again(r, app, &since) or_return; !again do return problem
	}
	debug_step(r, "launch", &t)
	r.launch_due = strings.clone(app, r.alloc)
	r.ios_app = r.launch_due
	return nil
}

iphone_terminate :: proc(r: ^Runner, app: string) -> Err {
	if _, e := iphone_ask(r.dev, {op = "terminate", bundle = app}); e != "" do return fmt.aprintf("could not stop %s: %s", app, e, allocator = r.alloc)
	return nil
}

// clearState: a phone's apps are out of reach, so the app is removed with its data and installed again.
iphone_clear :: proc(r: ^Runner, app: string) -> Err {
	p := r.dev.iphone
	if iphone_app_file == "" {
		return "clearState reinstalls the app on a real iPhone: name its file with --app-file <app.ipa> (or SPEEDRUN_APP_FILE)"
	}
	iphone_read_app(r.dev) or_return
	if p.app_id != app {
		return fmt.aprintf("clearState reinstalls the app on a real iPhone: --app-file is %s, not %s", p.app_id, app, allocator = r.alloc)
	}
	a, e := iphone_ask(r.dev, {op = "clear", bundle = app, app = iphone_app_file})
	if e != "" do return fmt.aprintf("could not reinstall %s: %s", app, e, allocator = r.alloc)
	if !a.staged do note(r, "the app was sent during the install: no copy was waiting on the phone")
	return nil
}

@(private = "file")
iphone_read_app :: proc(d: ^Device) -> Err {
	p := d.iphone
	if p.app_read do return nil
	a, e := iphone_ask(d, {op = "app", app = iphone_app_file})
	if e != "" do return e
	p.app_id, p.flutter, p.app_read = strings.clone(a.id, runtime.heap_allocator()), a.flutter, true
	return nil
}

// Whether `app` is built with Flutter, as far as its file tells.
iphone_flutter :: proc(r: ^Runner, app: string) -> bool {
	if iphone_app_file == "" || iphone_read_app(r.dev) != nil do return false
	return r.dev.iphone.app_id == app && r.dev.iphone.flutter
}

iphone_location :: proc(r: ^Runner, lat, lon: f64) -> Err {
	if _, e := iphone_ask(r.dev, {op = "location", lat = lat, lon = lon}); e != "" do return strings.clone(e, r.alloc)
	return nil
}

iphone_open_link :: proc(r: ^Runner, link: string) -> Err {
	req := make([dynamic]byte, context.temp_allocator)
	n: [2]byte
	_ = endian.put_u16(n[:], .Big, u16(len(link)))
	append(&req, u8(Op.Open_Url), n[0], n[1])
	append(&req, ..transmute([]byte)link)
	since: time.Tick
	for {
		body, _, ok := call(r.c, req[:])
		if !ok do return AGENT_LOST
		rd := Reader{b = body, ok = true}
		problem := rd_str(&rd, r.alloc)
		if problem == "" do return nil
		if again := iphone_start_again(r, "the app", &since) or_return; !again do return fmt.aprintf("could not open %s: %s", link, problem, allocator = r.alloc)
	}
}

// ---- permission prompts and system alerts ---------------------------------------------------------

// A phone's permissions cannot be set from outside: each is answered when iOS asks, as launchApp's
// `permissions:` say. What iOS asks, by words of its prompt, and the name flows use for it: iOS 17 to
// 26 write "Would Like to Access the Camera", iOS 27 "Allow ... to access your camera?". English only:
// in another language a prompt is left to the flow.
@(private = "file")
IPHONE_PROMPTS :: [][2]string {
	{"would like to send you notifications", "notifications"},
	{"access the camera", "camera"}, {"access your camera", "camera"},
	{"access the microphone", "microphone"}, {"access your microphone", "microphone"},
	{"photo library", "photos"}, {"access your photos", "photos"}, {"add to your photos", "photos"},
	{"use your location", "location"}, {"use your approximate location", "location"}, {"use your precise location", "location"},
	{"your contacts", "contacts"}, {"your calendar", "calendar"}, {"your reminders", "reminders"},
	{"use bluetooth", "bluetooth"}, {"find bluetooth devices", "bluetooth"}, {"find devices on local networks", "localNetwork"},
	{"find and connect to devices on your local network", "localNetwork"},
	{"motion & fitness", "motion"}, {"motion and fitness", "motion"}, {"speech recognition", "speech"},
	{"to use face id", "faceid"}, {"track your activity across", "userTracking"}, {"use siri", "siri"}, {"with siri?", "siri"},
	{"apple music", "medialibrary"}, {"control accessories", "homekit"}, {"access your home data", "homekit"},
}

// The answer for a prompt: "allow", "deny", or "" to leave it to the flow. asks: the permission, ""
// when the text is no prompt of iOS's. title: the prompt's own; more: the app's reason below it.
iphone_prompt_answer :: proc(perms: []Env_Pair, title: string, more := "") -> (answer, asks: string) {
	means :: proc(value: string) -> string {
		switch value {
		case "allow", "always", "inuse", "limited": return "allow"
		case "deny", "never":                       return "deny"
		}
		return ""
	}
	find: for text in ([]string{title, more}) {
		low := strings.to_lower(text, context.temp_allocator)
		for p in IPHONE_PROMPTS do if strings.contains(low, p[0]) {
			asks = p[1]
			break find
		}
	}
	if asks == "" do return "", ""
	// One the flow does not name, and no `all`: as the ones it names, when they agree. A flow that
	// allows the microphone meets iOS's question about speech as well.
	agree := len(perms) > 0
	for p in perms do agree &&= means(p.value) == means(perms[0].value)
	if agree do answer = perms[0].value
	for p in perms do if p.key == "all" do answer = p.value
	for p in perms do if p.key == asks do answer = p.value
	// Location's second question, from "while using" to "always": only a flow that allows that says yes.
	if answer == "inuse" && asks == "location" && strings.contains(strings.to_lower(title, context.temp_allocator), "not using the app") do return "deny", asks
	return means(answer), asks
}

// The button of a prompt that gives this answer: -1 when none does.
iphone_prompt_button :: proc(labels: []string, answer: string) -> int {
	refuses :: proc(l: string) -> bool {
		return (strings.has_prefix(l, "don") && strings.contains(l, "allow")) || strings.has_prefix(l, "ask app not") || l == "keep only while using"
	}
	// The widest yes first: a location asked "Once" is asked again at the next start.
	YES :: []string{"change to always allow", "allow while using app", "allow full access", "allow access to all photos", "allow all photos", "allow", "ok", "continue", "share all contacts", "allow once"}
	if answer == "allow" {
		for want in YES do for label, i in labels do if strings.to_lower(label, context.temp_allocator) == want do return i
		for label, i in labels {
			if strings.has_prefix(strings.to_lower(label, context.temp_allocator), "allow") do return i
		}
		return -1
	}
	for label, i in labels do if refuses(strings.to_lower(label, context.temp_allocator)) do return i
	for label, i in labels do if strings.to_lower(label, context.temp_allocator) == "cancel" do return i
	return -1
}

// An alert iOS leaves over the app that only says something (iphone_start_again): it takes every touch
// until it is closed, in this flow and the ones after it. By its whole title, and only with Cancel as
// its one button: that closes it, and trusts or allows nothing.
@(private = "file")
IPHONE_NOTICE :: "Unable to Verify App"
@(private = "file")
IPHONE_SYSTEM :: "com.apple.springboard"

// What the screen shows of iOS's own (an alert, over the app): answered or closed. tapped: read again.
iphone_answer_alert :: proc(r: ^Runner) -> (tapped: bool, ok: bool) {
	if len(r.h.roots) == 0 do return false, true
	alert, button := iphone_alert(r.h.nodes[:], r.prompts[:])
	if button < 0 && r.starting {
		alert, button = iphone_left_over(r.h.nodes[:])
		// Counted once it has gone. One that is still there after three presses is left alone: a second of
		// the same title can have been behind the first.
		title := ""
		if button >= 0 do title = r.h.nodes[alert].desc if r.h.nodes[alert].desc != "" else "(no title)"
		if r.left_over != "" && r.left_over != title do r.dev.iphone.left_over += 1
		if r.left_over != title do r.left_presses = 0
		if button >= 0 && r.left_presses == 3 do button = -1
		if button >= 0 do r.left_over, r.left_presses = strings.clone(title, r.alloc), r.left_presses + 1
		else do r.left_over = ""
	}
	if button < 0 do return false, true
	if r.h.nodes[alert].desc == IPHONE_NOTICE do r.dev.iphone.notices += 1
	b := r.h.nodes[button]
	note(r, "system alert %q: tapping %q", r.h.nodes[alert].desc, b.desc if b.desc != "" else b.text)
	if _, tok := op_press(r.c, b.left + (b.right - b.left) / 2, b.top + (b.bottom - b.top) / 2, frame_tap_ms(r)); !tok do return false, false
	return true, true
}

// The first of iOS's alerts that is answered or closed here, and the button that does it: -1 when
// there is none. The app's own alerts are the flow's, whatever they say: iOS's are in its own screen,
// whose root the helper names.
iphone_alert :: proc(nodes: []H_Node, perms: []Env_Pair) -> (alert, button: int) {
	system := false
	for n, i in nodes {
		if n.depth == 0 do system = n.id == IPHONE_SYSTEM || n.id == IPHONE_BLIND
		if !system || n.class != "Alert" do continue
		text, buttons, labels := iphone_alert_parts(nodes, i)
		answer, asks := iphone_prompt_answer(perms, n.desc, text)
		pick := -1
		if asks != "" {
			if answer == "" do continue // the flow's own steps answer it
			pick = iphone_prompt_button(labels[:], answer)
		} else if n.desc == IPHONE_NOTICE && len(labels) == 1 && labels[0] == "Cancel" {
			pick = 0
		}
		if pick >= 0 do return i, buttons[pick]
	}
	return -1, -1
}

@(private = "file")
iphone_alert_parts :: proc(nodes: []H_Node, alert: int) -> (said: string, buttons: []int, labels: []string) {
	text := strings.builder_make(context.temp_allocator)
	at := make([dynamic]int, 0, 4, context.temp_allocator)
	names := make([dynamic]string, 0, 4, context.temp_allocator)
	for k in alert + 1 ..< len(nodes) {
		c := nodes[k]
		if c.depth <= nodes[alert].depth do break
		if c.class == "Button" {
			append(&at, k)
			append(&names, c.desc if c.desc != "" else c.text)
		} else if c.class == "StaticText" {
			strings.write_byte(&text, '\n')
			strings.write_string(&text, c.desc if c.desc != "" else c.text)
		}
	}
	return strings.to_string(text), at[:], names[:]
}

// An alert of iOS's that is over the screen before a flow's first step is no business of that flow's:
// another app, an earlier flow or iOS itself left it, and it takes every touch of this flow and of all
// that follow. It is closed with the button that puts it off and changes nothing. Not one about
// something a person has to decide, whatever its buttons say, and no permission prompt.
iphone_left_over :: proc(nodes: []H_Node) -> (alert, button: int) {
	DECIDES :: []string {
		"trust", "password", "passcode", "apple account", "apple id", "icloud", "sign in", "pay", "purchase", "subscri", "delete", "erase",
		"remove", "install", "update", "reset", "emergency", "sos", "verification", "share", "airdrop",
		"pairing", "to pair", "to connect", "to join", "would like", "wants to",
	}
	CLOSES :: []string{"cancel", "not now", "close", "later", "dismiss", "remind me later", "ignore"}
	system := false
	scan: for n, i in nodes {
		if n.depth == 0 do system = n.id == IPHONE_SYSTEM || n.id == IPHONE_BLIND
		if !system || n.class != "Alert" do continue
		text, buttons, labels := iphone_alert_parts(nodes, i)
		if _, asks := iphone_prompt_answer(nil, n.desc, text); asks != "" do continue
		said := strings.to_lower(strings.concatenate({n.desc, "\n", text, "\n", strings.join(labels, "\n", context.temp_allocator)}, context.temp_allocator), context.temp_allocator)
		for w in DECIDES do if strings.contains(said, w) do continue scan
		for want in CLOSES do for l, k in labels do if strings.to_lower(l, context.temp_allocator) == want do return i, buttons[k]
	}
	return -1, -1
}

// ---- a phone whose screen cannot be read ------------------------------------------------------------

// iOS can switch off the reading of an app's elements once the app was installed again, for every test
// tool. The app is in front and in order, and each flow fails on its first step. Only a restart of the
// phone has been seen to help. The helper says it in its root's id (Screen.swift, blind).
@(private = "file")
IPHONE_BLIND :: "com.apple.springboard.blind"
@(private = "file")
IPHONE_BLIND_WHY :: "Not run: iOS lets no test tool read the app's screen, as can happen once an app was installed again. It is a fault of iOS's, not of the app"
IPHONE_LOOKS :: 2 // more looks before it is believed: the helper takes 8 s for each
@(private = "file")
IPHONE_RESTARTS :: 2 // of the phone, in a run

// After a read: whether the app's screen can be read, once all that may be tried has been. false: this
// step cannot be done (r.not_run says why). After a restart of the phone the next one can. (A helper
// that was started anew has not helped: it is the phone.) looked: it was read again until it could be.
iphone_sees :: proc(r: ^Runner) -> (sees, looked: bool) {
	p := r.dev.iphone
	is_blind :: proc(r: ^Runner) -> bool { return len(r.h.roots) > 0 && r.h.nodes[r.h.roots[0]].id == IPHONE_BLIND }
	start := time.tick_now()
	for look := 0; is_blind(r); look += 1 {
		if look == IPHONE_LOOKS {
			iphone_give_up(r)
			return false, true
		}
		looked = true
		note(r, "iOS lets nobody read the app's screen: looking again")
		if !read_screen_once(r) do return false, true
	}
	// The time it took is none of the time the step has for its element.
	if looked do r.last_interaction = time.tick_add(r.last_interaction, time.tick_since(start))
	if len(r.h.roots) > 0 && r.h.nodes[r.h.roots[0]].id != IPHONE_SYSTEM do p.seen = true
	return true, looked
}

@(private = "file")
iphone_give_up :: proc(r: ^Runner) {
	p := r.dev.iphone
	// Another restart only when an app's screen could be read since the last.
	if iphone_may_restart && p.restarts < IPHONE_RESTARTS && (p.restarts == 0 || p.seen) {
		p.restarts += 1
		p.seen = false
		fmt.println("iOS no longer lets the app's screen be read: restarting the iPhone")
		if e := iphone_again(r, "reboot"); e == "" {
			r.not_run = strings.clone(IPHONE_BLIND_WHY + ". The iPhone was restarted for the steps after this one.", r.alloc)
			return
		} else do p.blind_why = strings.clone(e, runtime.heap_allocator())
	}
	p.blind = true
	r.not_run = strings.clone(iphone_given_up(r.dev), r.alloc)
}

// Why no flow can be run on this phone any more, "" when they can.
iphone_given_up :: proc(d: ^Device) -> string {
	if d.iphone == nil || !d.iphone.blind do return ""
	if !iphone_may_restart do return IPHONE_BLIND_WHY + ". Restart the iPhone (--restart-phone lets speedrun do it)."
	return fmt.tprintf("%s. Restarting the iPhone did not help%s%s.", IPHONE_BLIND_WHY, ": " if d.iphone.blind_why != "" else "", d.iphone.blind_why)
}

// The phone restarted, with its helper, and a connection to that.
@(private = "file")
iphone_again :: proc(r: ^Runner, op: string) -> (err: string) {
	net.close(r.c.sock)
	if _, e := iphone_ask(r.dev, {op = op}); e != "" do return e
	if e := iphone_wait_agent(r.dev); e != "" do return e
	c, ok := connect(agent_port(r.dev))
	if !ok do return "the helper does not answer"
	r.c^ = c
	return ""
}

// Whether the element is a control of UIKit's, or in one of its bars, sheets or alerts: those ignore a
// short touch now and then (IPHONE_FRAME_TAP_MS). React Native's own buttons are not, and lose a long
// one beside a list that scrolls by itself.
iphone_uikit :: proc(nodes: []H_Node, el: int) -> bool {
	switch nodes[el].class {
	case "Switch", "Toggle", "CheckBox": return true
	}
	if strings.has_prefix(nodes[el].class, "ElementType") do return true
	for p := nodes[el].parent; p >= 0; p = nodes[p].parent {
		switch nodes[p].class {
		case "TabBar", "NavigationBar", "Toolbar", "Sheet", "Alert": return true
		}
	}
	return false
}

// What the screen's listing has at a point: the smallest there, the later one of two alike. -1: nothing.
iphone_at :: proc(nodes: []H_Node, x, y: i32) -> int {
	found, least := -1, max(i64)
	for n, k in nodes do if x >= n.left && x < n.right && y >= n.top && y < n.bottom {
		if area := i64(n.right - n.left) * i64(n.bottom - n.top); area <= least do found, least = k, area
	}
	return found
}

// ---- where a list's drag begins ---------------------------------------------------------------------

// A control of UIKit's keeps a drag that begins on it: the list does not move, and a slider or a wheel
// changes its value instead. Names as Screen.swift gives them, a number where it has none.
@(private = "file")
keeps_drags :: proc(class: string) -> bool {
	switch class {
	case "Switch", "Toggle": return true
	case "TabBar", "Toolbar", "NavigationBar": return true // over a list, and no part of it
	case "ElementType33", "ElementType37", "ElementType38", "ElementType39": return true // slider, segmented control, picker, its wheel
	case "ElementType51", "ElementType79": return true // date picker, stepper
	}
	return false
}

@(private = "file")
DRAG_CLEAR :: 8 // a control takes touches a little outside its frame

@(private = "file")
over_any :: proc(nodes: []H_Node, x, y: i32, which: proc(n: H_Node) -> bool) -> bool {
	for n in nodes do if n.right > n.left && n.bottom > n.top && which(n) {
		if x >= n.left - DRAG_CLEAR && x < n.right + DRAG_CLEAR && y >= n.top - DRAG_CLEAR && y < n.bottom + DRAG_CLEAR do return true
	}
	return false
}

@(private = "file")
pressable_row :: proc(n: H_Node) -> bool {
	switch n.class {
	case "StaticText", "Image", "Window", "Application", "ScrollView", "Table", "CollectionView", "ActivityIndicator", "StatusBar": return false
	case "Other", "Group": return n.desc != "" && n.bottom - n.top < 300
	}
	return true
}

// The height nearest y at which a drag can begin at x: inside the list's middle four fifths, where no
// node is of that kind, at least `apart` from y, and `long` or more from `to`, where it ends, in the same
// direction. -1: none.
@(private = "file")
drag_height :: proc(nodes: []H_Node, list: [4]i32, x, y, to, apart, long: i32, kind: proc(n: H_Node) -> bool) -> i32 {
	edge := (list[3] - list[1]) / 10
	for off := apart; off < list[3] - list[1]; off += DRAG_CLEAR {
		for at in ([2]i32{y - off, y + off}) {
			if at != y && (at < list[1] + edge || at > list[3] - edge) do continue
			if (at > to) != (y > to) || abs(at - to) < min(abs(y - to), long) do continue
			if !over_any(nodes, x, at, kind) do return at
		}
	}
	return -1
}

// Where an up or down drag to the height `to` begins, when y is the usual height. On no control that
// would keep it. attempt: how many drags have moved nothing before any did: what they began on may be a
// view that keeps them and does not say so. So the second begins at another height, on nothing to
// press, and the third at the list's left edge: lists leave a margin there.
iphone_drag_begins :: proc(nodes: []H_Node, list: [4]i32, x, y, to: i32, attempt: int) -> (i32, i32) {
	OTHER :: 48
	EDGE :: 10 // past iOS's own edge gestures
	control :: proc(n: H_Node) -> bool { return keeps_drags(n.class) }
	usual := abs(y - to)
	begins := drag_height(nodes, list, x, y, to, 0, min(usual, 100), control)
	if begins < 0 do begins = y
	switch attempt % 3 {
	case 0: return x, begins
	case 1:
		// Nearly as long as the usual drag: the ones after it begin there too.
		if h := drag_height(nodes, list, x, begins, to, OTHER, usual * 2 / 3, pressable_row); h >= 0 do return x, h
	}
	h := drag_height(nodes, list, list[0] + EDGE, y, to, 0, min(usual, 100), control)
	return list[0] + EDGE, h if h >= 0 else y
}

// The same on the screen as it was last read: in the list under the screen's center, and after three
// drags that moved nothing in the one around it: a small list inside a page can be at its end.
// placed: false when there is no list on it (yet).
iphone_place_drag :: proc(r: ^Runner, dir: Swipe_Dir, to: i32, attempt: int) -> (x, y: i32, placed: bool) {
	list: int
	x = r.w / 2
	y, placed, list = drag_start(r, x, r.h_px / 2, dir)
	if !placed || list < 0 do return
	area := iphone_drag_area(r.h.nodes[:], list, attempt / 3, x, r.w, r.h_px, dir)
	if area[3] <= area[1] do return
	if y < area[1] || y >= area[3] do y = (area[1] + area[3]) / 2
	x, y = iphone_drag_begins(r.h.nodes[:], area, x, y, to, attempt)
	return
}

// What a drag may begin on: this list, as far as it shows, or the `out`th list around it, without the
// one inside it that did not move: below that one for a drag up, above it for a drag down, so that it
// has a way to go. Lists that leave no such place are passed over. After the outermost, this one again.
iphone_drag_area :: proc(nodes: []H_Node, list, out: int, x, w, h: i32, dir: Swipe_Dir) -> [4]i32 {
	LEAST :: 40 // high enough for a finger
	HOME :: 40 // iOS's own at the bottom: a drag up from there leaves the app
	shows :: proc(n: H_Node, w, h: i32) -> [4]i32 { return {max(n.left, 0), max(n.top, 0), min(n.right, w), min(n.bottom, h)} }
	areas: [8][4]i32
	areas[0] = shows(nodes[list], w, h)
	n, inner := 1, areas[0]
	for k := nodes[list].parent; k >= 0 && n < len(areas); k = nodes[k].parent {
		if !scroll_container(nodes[k]) do continue
		a := shows(nodes[k], w, h)
		if x < a[0] || x >= a[2] do continue
		free := a
		if dir == .Up do free[1], free[3] = max(a[1], inner[3]), min(a[3], h - HOME)
		else do free[3] = min(a[3], inner[1])
		inner = a
		if free[3] - free[1] < LEAST do continue
		areas[n] = free
		n += 1
	}
	return areas[out % n]
}

// ---- an element that cannot be centred --------------------------------------------------------------

// This many drags in a row that moved nothing: the list is at its end. One can have met a list that was
// still loading.
IPHONE_END :: 2

// How many there have been, after one more. same: the list reads as before the drag, once it came to
// rest; empty: it has no text yet.
iphone_unmoved :: proc(before: int, same, empty: bool) -> int {
	return before + 1 if same && !empty else 0
}

// ---- bringing in an element nearly as high as its list ----------------------------------------------

// bring_in's margin for an element h high: what its list leaves free around it, half on each side, and
// no more than the usual one. -1: not on a real iPhone, in no list, or higher than its list shows.
iphone_fit_margin :: proc(r: ^Runner, el: int, h, margin: i32) -> i32 {
	if r.dev.iphone == nil do return -1
	return fit_margin(r.h.nodes[:], el, h, margin, r.h_px)
}

fit_margin :: proc(nodes: []H_Node, el: int, h, margin, screen: i32) -> i32 {
	for p := nodes[el].parent; p >= 0; p = nodes[p].parent {
		if !scroll_container(nodes[p]) do continue
		free := min(nodes[p].bottom, screen) - max(nodes[p].top, 0) - h
		return min(margin, free / 2) if free > 0 else -1
	}
	return -1
}

// ---- hiding the keyboard ----------------------------------------------------------------------------

// Where hideKeyboard's short drags start: the point nearest the screen's center, above the keyboard,
// that nothing to press is at. From the center itself, as on a simulator, a drag this short was a
// press of what lay under it: it opened a meal's menu in a chat, and the keyboard stayed. The center
// when no point is free.
iphone_drag_start :: proc(nodes: []H_Node, w, h, keyboard_top: i32) -> (x, y: i32) {
	CLEAR :: 8 // a control takes touches a little outside its frame
	x, y = w / 2, h / 2
	pressable :: proc(nodes: []H_Node, k: int, w, h: i32) -> bool {
		n := nodes[k]
		if n.right <= n.left || n.bottom <= n.top do return false
		if i64(n.right - n.left) * i64(n.bottom - n.top) > i64(w) * i64(h) / 2 do return false // the screen's own containers
		switch n.class {
		case "StaticText", "Image", "Window", "Application", "ScrollView", "Table", "CollectionView", "ActivityIndicator": return false
		case "Other", "Group": return n.desc != "" // React Native's buttons can read as these, named
		}
		return true
	}
	taken := make([dynamic]int, 0, len(nodes), context.temp_allocator)
	for _, k in nodes do if pressable(nodes, k, w, h) do append(&taken, k)
	step := max(min(w, h) / 40, 1)
	best := max(i64)
	for py := h / 10; py < min(h * 9 / 10, keyboard_top - CLEAR); py += step {
		for px := w / 10; px < w * 9 / 10; px += step {
			away := i64(px - w / 2) * i64(px - w / 2) + i64(py - h / 2) * i64(py - h / 2)
			if away >= best do continue
			free := true
			for k in taken {
				n := nodes[k]
				if px >= n.left - CLEAR && px < n.right + CLEAR && py >= n.top - CLEAR && py < n.bottom + CLEAR {
					free = false
					break
				}
			}
			if free do best, x, y = away, px, py
		}
	}
	return
}
