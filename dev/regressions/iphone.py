#!/usr/bin/env python3
"""Fork: speedrun against a made-up iPhone, for what a real one cannot be made to do: iOS refusing to
start an app it cannot verify, and the alerts it leaves. Needs no phone and no Mac.

  python3 dev/regressions/iphone.py [path/to/speedrun] [--slow]

This file is also the made-up phone: speedrun runs it in place of speedrun-iphone
(SPEEDRUN_IPHONE_BRIDGE), and it speaks the bridge's protocol (iphone/control.go) and the helper's
(Agent.swift) as far as these flows need. --slow: also the start that is refused to the end, 2 min.
"""
import json, os, re, socket, struct, subprocess, sys, tempfile, threading, time

UDID = "00000000-0000000000000000"
IOS = "com.apple.springboard"
REFUSED = "Unable to launch com.example.app because its profile has not been explicitly trusted by the user"
CANCEL, ALLOW, OTHER = (60, 500, 180, 540), (200, 500, 320, 540), (60, 600, 320, 640)


class Phone:
    """state: what is in front, the alerts over it, how many starts are still refused."""

    def __init__(self, scene):
        self.s, self.front, self.lock = scene, IOS, threading.Lock()
        self.offset = 0  # how far the list (rows) is scrolled
        self.alerts = [scene["left"]] if scene.get("left") else []

    def log(self, **what):
        with open(os.environ["FAKE_LOG"], "a") as f:
            f.write(json.dumps({"at": round(time.time(), 2), **what}) + "\n")

    def launch(self):
        self.log(launch=True)
        if self.s.get("refuse", 0) > 0:
            self.s["refuse"] -= 1
            if self.s.get("alert"):
                self.alerts.append(self.s["alert"])
            return REFUSED
        self.front = "app"
        if self.s.get("prompt"):
            self.alerts.append(self.s["prompt"])
        return ""

    def nodes(self):
        root = lambda label, id: (0, (0, 0, 390, 844), "", label, id, "Application")
        if self.s.get("blind") and self.front == "app":  # for so many looks, until a reboot, or for ever (never)
            yield root(" ", IOS + ".blind")
        elif self.alerts:
            title, text, buttons = self.alerts[0]
            yield root(" ", IOS)
            yield 1, (40, 300, 350, 560), "", title, "", "Alert"
            yield 2, (60, 320, 330, 340), "", title, "", "StaticText"
            yield 2, (60, 350, 330, 480), "", text, "", "StaticText"
            for label, box in zip(buttons, (CANCEL, ALLOW)):
                yield 2, box, "", label, "", "Button"
        elif self.front == "app":
            yield root("App", "")
            yield 1, (40, 60, 350, 90), "", "Hello", "", "StaticText"
            if self.s.get("rows"):
                yield 1, (0, 100, 390, 844), "", "", "", "ScrollView"
                for i in range(self.s["rows"]):
                    top = 100 + 60 * i - self.offset
                    yield 2, (20, top, 370, top + 60), "", f"Row {i}", f"row-{i}", "Other"
            if self.s.get("bar"):  # its top
                yield 1, (0, self.s["bar"], 390, 844), "", "", "", "Other"
                yield 1, (20, self.s["bar"], 370, 844), "", "Next", "", "Button"
            if self.s.get("ribbon"):  # says something, and lets touches through
                yield 1, (0, 750, 390, 844), "", "Offline", "ribbon", "Other"
            if self.s.get("own"):
                title, text, buttons = self.s["own"]
                yield 1, (40, 300, 350, 560), "", title, "", "Alert"
                for label, box in zip(buttons, (CANCEL, ALLOW)):
                    yield 2, box, "", label, "", "Button"
        else:
            yield root(" ", IOS)

    def hit(self, x, y):
        """The node a touch reaches: what is drawn last there and takes touches."""
        found = -1, (0, 0, 0, 0)
        for k, (_, b, _, label, id, kind) in enumerate(self.nodes()):
            if b[0] <= x < b[2] and b[1] <= y < b[3] and label.strip() and kind != "Application" and id != "ribbon":
                found = k, b
        return found

    def swipe(self, y1, y2):
        self.offset = max(0, min(self.offset + y1 - y2, 60 * self.s["rows"] - 744))
        self.log(swipe=self.offset)
        self.s["rows"] = self.s.pop("later", self.s["rows"])  # the rest of a list that was still loading

    def press(self, x, y):
        inside = lambda b: b[0] <= x < b[2] and b[1] <= y < b[3]
        hit = None
        if self.alerts:
            for label, box in zip(self.alerts[0][2], (CANCEL, ALLOW)):
                if inside(box):
                    hit = label
            if hit and not self.s.get("stuck"):
                self.alerts.pop(0)
        self.log(press=hit, at_=(x, y))


def text(s):
    b = s.encode()
    return struct.pack(">H", len(b)) + b


def helper(phone, c, take):
    """One client of the helper: an op, its fields, its answer."""
    while True:
        op = take(1)[0]
        string = lambda: take(struct.unpack(">H", take(2))[0]).decode()
        ints = lambda n: struct.unpack(f">{n}i", take(4 * n))
        with phone.lock:
            if op == 10:  # SCREEN
                nodes = list(phone.nodes())
                if isinstance(phone.s.get("blind"), int) and phone.front == "app":
                    phone.s["blind"] -= 1
                body = struct.pack(">I", len(nodes))
                for depth, box, value, label, id, kind in nodes:
                    body += struct.pack(">HiiiiB", depth, *box, 34) + b"".join(map(text, (value, label, id, kind, "", ""))) + b"\0\0"
                body += b"\0"
            elif op in (3, 13):  # TAP, PRESS
                x, y = ints(2 if op == 3 else 3)[:2]
                phone.press(x, y)
                body = struct.pack(">IIB", 0, 0, 3)
            elif op == 7:  # SWIPE
                _, y1, _, y2, _, _ = ints(6)
                phone.swipe(y1, y2)
                body = struct.pack(">IIB", 0, 0, 3)
            elif op == 28:  # STEADY
                ints(5)
                moved = phone.s.get("moved", 0)
                phone.s["moved"] = max(moved - 1, 0)
                phone.log(steady=int(moved > 0))
                body = struct.pack(">BI", int(moved > 0), 0)
            elif op == 24:  # HIT
                k, box = phone.hit(*ints(2))
                body = struct.pack(">5i", k, *box)
            elif op == 5:  # SETTLE
                ints(3)
                body = struct.pack(">BIIBIIIIII", 0, 0, 0, 0, 0, 1, 0, 0, 0, 0)
            elif op == 17:  # LAUNCHED
                string(), ints(1)
                body = b"\1" if phone.front == "app" else b"\0"
            elif op == 16:  # INFO
                body = text(UDID) + text(f"iPhone - iOS 27.0 - {UDID}") + text("made-up")
            elif op == 14:  # SCREENSHOT
                body = struct.pack(">I", 0)
            elif op in (1, 12, 15):  # PING, MARK, QUIT
                body = b""
            else:
                phone.log(unknown_op=op)
                return
        c.sendall(struct.pack(">II", len(body) + 4, 0) + body)


def control(phone, c, take):
    while True:
        q = json.loads(take(struct.unpack(">I", take(4))[0]))
        with phone.lock:
            a = {"error": phone.launch() if q["op"] == "launch" else ""}
            if q["op"] in ("restart", "reboot"):
                phone.log(again=q["op"])
                if phone.s.get("blind") == q["op"]:
                    phone.s["blind"] = phone.s.pop("then", None)
                if q["op"] == "reboot":
                    phone.front = IOS
        b = json.dumps(a).encode()
        c.sendall(struct.pack(">I", len(b)) + b)


def listen(phone, serve):
    l = socket.create_server(("127.0.0.1", 0))

    def client(c):
        def take(n):
            b = b""
            while len(b) < n:
                got = c.recv(n - len(b))
                if not got:
                    raise EOFError
                b += got
            return b

        try:
            if take(32).decode() == os.environ["SPEEDRUN_TOKEN"]:
                serve(phone, c, take)
        except (EOFError, OSError):
            pass
        c.close()

    def loop():
        while True:
            threading.Thread(target=client, args=(l.accept()[0],), daemon=True).start()

    threading.Thread(target=loop, daemon=True).start()
    return l.getsockname()[1]


def bridge():
    if sys.argv[1] == "list":
        print(f"{UDID}\tiPhone\t27.0\tiPhone")
        return
    phone = Phone(json.loads(os.environ["FAKE_SCENE"]))
    print(json.dumps({"agent": listen(phone, helper), "control": listen(phone, control), "name": f"iPhone - iOS 27.0 - {UDID}"}), flush=True)
    sys.stdin.read()


# ---- the checks ---------------------------------------------------------------------------------

UNVERIFIED = ("Unable to Verify App", "An Internet connection is required to verify trust of the developer "
              "“Apple Development: Jane Doe (ABCDE12345)”. This app will not be available until verified.")
CAMERA = ("Allow “App” to access your camera?", "For a picture from your photo library", ("Don’t Allow", "Allow"))
LEFT = ("Turn On Location Services to Allow “Maps” to Determine Your Location", "", ("Settings", "Cancel"))
ACCOUNT = ("Apple Account Verification", "Enter the password for “jane@example.com”.", ("Settings", "Not Now"))
OWN = ("Could not save to your photo library", "", ("OK",))


def check(speedrun, name, scene, passes, launches, pressed, says=(), never=(), launch="launchApp", then="assertVisible: Hello", swipes=None, more=(), again=None):
    with tempfile.TemporaryDirectory() as d:
        flow, log = os.path.join(d, "flow.yaml"), os.path.join(d, "log")
        open(log, "w").close()
        with open(flow, "w") as f:
            f.write(f"appId: com.example.app\n---\n- {launch}\n- {then}\n")
        env = {**os.environ, "SPEEDRUN_IPHONE_BRIDGE": os.path.abspath(__file__), "FAKE_SCENE": json.dumps(scene), "FAKE_LOG": log,
               "SPEEDRUN_NO_UPDATE_CHECK": "1"}
        t = time.time()
        r = subprocess.run([speedrun, "test", "--platform", "ios", "--device", UDID, "--plain", "--debug-output", os.path.join(d, "debug"), *more, flow],
                           env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=300)
        seen = [json.loads(l) for l in open(log)]
    got = (r.returncode == 0, sum("launch" in e for e in seen), [e["press"] for e in seen if "press" in e])
    if launches is None:  # as many as fit: each with its alert closed, and nothing else pressed
        launches, pressed = max(got[1], 10), ["Cancel"] * len(got[2])
    wrong = [f"got (passed, starts, presses) {got}"] if got != (passes, launches, pressed) else []
    went = [e["swipe"] for e in seen if "swipe" in e]
    tried = [e["again"] for e in seen if "again" in e]
    if again is not None and tried != again:
        wrong.append(f"got {tried}")
    if swipes is not None and went != swipes:
        wrong.append(f"got the list scrolled to {went}")
    wrong += [f"does not say {s!r}" for s in says if not re.search(s, r.stdout)] + [f"says {s!r}" for s in never if re.search(s, r.stdout)]
    wrong += [f"asked for op {e['unknown_op']}, which the made-up phone does not know" for e in seen if "unknown_op" in e]
    print(f"[{'FAILED' if wrong else 'Passed'}] {name} ({time.time() - t:.0f}s)" + "".join("\n    " + w for w in wrong), flush=True)
    if wrong:
        print(r.stdout)
    return not wrong


def main():
    args = [a for a in sys.argv[1:] if a != "--slow"]
    sr = os.path.abspath(args[0] if args else "./speedrun")
    unverified = (*UNVERIFIED, ("Cancel",))
    deny = "launchApp: {permissions: {camera: deny}}"
    ok = [
        check(sr, "refused twice, then verified", {"refuse": 2, "alert": unverified}, True, 3, ["Cancel"] * 2,
              ['"Unable to Verify App" at 1 start:', "not a fault of the app", "Started again until iOS let it"]),
        check(sr, "refused for another reason", {"refuse": 9}, False, 1, [], ["explicitly trusted"], ["Unable to Verify", "Not run"]),
        check(sr, "that alert with a button that decides", {"refuse": 9, "alert": (*UNVERIFIED, ("Cancel", "Trust"))}, False, 1, [],
              ["explicitly trusted"], ["Not run"]),
        check(sr, "iOS's prompt is answered yes", {"prompt": CAMERA}, True, 1, ["Allow"]),
        check(sr, "iOS's prompt is answered no", {"prompt": CAMERA}, True, 1, ["Don’t Allow"], launch=deny),
        check(sr, "the app's own alert is left alone", {"own": OWN}, True, 1, []),
        check(sr, "an alert from before the flow is closed", {"left": LEFT}, True, 1, ["Cancel"], ["Closed 1 alert of iOS's that was"]),
        check(sr, "one that stays is pressed three times", {"left": LEFT, "stuck": True}, False, 1, ["Cancel"] * 3, never=["Closed 1 alert"]),
        check(sr, "one about an account is not", {"left": ACCOUNT}, False, 1, [], never=["Closed 1 alert"]),
    ]
    center = lambda ms: f"scrollUntilVisible: {{element: {{id: row-11}}, centerElement: true, timeout: {ms}}}"
    ok += [
        check(sr, "at the list's end an element is taken where it is", {"rows": 12}, True, 1, [], then=center(20000), swipes=[0, 0]),
        check(sr, "not while the list is still loading", {"rows": 12, "later": 30}, True, 1, [], then=center(20000), swipes=[0, 368]),
        check(sr, "not under a bar", {"rows": 12, "bar": 750}, False, 1, [], ["No visible element found"], then=center(5000)),
        check(sr, "a part that shows above the bar is enough", {"rows": 12, "bar": 785}, True, 1, [], then=center(20000)),
        check(sr, "what lets touches through is no bar", {"rows": 12, "ribbon": True}, True, 1, [], then=center(20000)),
    ]
    retry = "retry: {maxRetries: 1, commands: [{launchApp: {}}, {assertVisible: Hello}]}"
    maybe = "assertVisible: {text: Hello, optional: true}"
    unread = "Not run: iOS lets no test tool"
    restart = ["--restart-phone"]
    ok += [
        check(sr, "a tap asks whether its element holds still", {"rows": 12}, True, 1, [None], then="tapOn: {text: Row 2, retryTapIfNoChange: false}"),
        check(sr, "and looks again when it has moved", {"rows": 12, "moved": 2}, True, 1, [None], then="tapOn: {text: Row 2, retryTapIfNoChange: false}"),
        check(sr, "a screen that cannot be read for a moment", {"blind": 2}, True, 1, [], never=["Not run"], again=[]),
        check(sr, "no restart of the phone unless it is allowed", {"blind": "reboot"}, False, 1, [], [unread, "--restart-phone"], again=[]),
        check(sr, "no flow passes that nobody could look at", {"blind": "reboot"}, False, 1, [], [unread], then=maybe, again=[]),
        check(sr, "nor one in an optional sub-flow", {"blind": "reboot"}, False, 1, [], [unread],
              then="runFlow: {optional: true, commands: [{assertVisible: Hello}]}", again=[]),
        check(sr, "the phone is restarted, and a retry goes on", {"blind": "reboot"}, True, 2, [], ["restarting the iPhone"], launch=retry, more=restart, again=["reboot"]),
        check(sr, "and given up when that does not help", {"blind": "never"}, False, 2, [], [unread, "did not help"], launch=retry, more=restart, again=["reboot"]),
    ]
    if "--slow" in sys.argv:
        ok.append(check(sr, "never verified", {"refuse": 999, "alert": unverified}, False, None, None, ["Not run: ", "not a fault of the app"]))
    sys.exit(0 if all(ok) else 1)


if __name__ == "__main__":
    bridge() if os.environ.get("FAKE_SCENE") and len(sys.argv) > 1 and sys.argv[1] in ("list", "serve") else main()
