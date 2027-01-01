// Fork: what only a real iPhone needs (host/iphone.odin is the computer's side). On a simulator
// none of it runs: RealPhone.on is false there.
import XCTest

enum RealPhone {
    #if targetEnvironment(simulator)
    static let on = false
    #else
    static let on = true
    #endif

    /// The phone as INFO describes it: its id comes from the computer (a phone does not tell an app).
    static func info() -> (udid: String, description: String) {
        let env = ProcessInfo.processInfo.environment
        let udid = env["SPEEDRUN_UDID"] ?? ""
        return (udid, "\(env["SPEEDRUN_MODEL"] ?? UIDevice.current.model) - iOS \(UIDevice.current.systemVersion) - \(udid)")
    }

    /// OPEN_URL: the link opened as from outside the app, by the app registered for it. The
    /// test daemon's call first (it returns once iOS took the link; WebDriverAgent uses it too),
    /// else XCTest's own, which can wait for the app to go idle.
    static func open(_ link: String) throws {
        guard let url = URL(string: link) else { throw AgentError(message: "not a link: \(link)") }
        if let done = try Private.openDefaultApplication(for: url) {
            if let problem = done { throw AgentError(message: problem) }
            return
        }
        guard #available(iOS 16.4, *) else { throw AgentError(message: "opening a link needs iOS 16.4 or later") }
        onMain { XCUIDevice.shared.system.open(url) }
    }
}

/// A real iPhone takes the agent's keys for a hardware keyboard's: about 0.4 s after the first it
/// puts its own keyboard away, and brings it back 1.5 to 2 s after the typing began. The page moves
/// down and up again with it, so a tap in between lands where its button no longer is (16 of 20
/// lost in a form whose button sits above the keyboard, none of 20 with this wait). A settle after
/// keys ends only once the keyboard is back at rest, or will not come back.
final class KeyboardReturn {
    /// The keyboard goes within this long of the last key, if it goes at all.
    private static let goesNs: UInt64 = 900_000_000
    /// It comes back within this long of the last key. One that does not is not waited for longer.
    private static let backNs: UInt64 = 3_500_000_000
    /// Gone with no field focused for this long: the app closed it (a code sent, Return pressed).
    private static let closedNs: UInt64 = 600_000_000

    private var keysAt: UInt64 = 0 // 0: no keys to wait for
    private var wentAt: UInt64 = 0
    private var unfocusedAt: UInt64 = 0
    private var lastTop: Int32?
    private var focusKnown = false

    /// Keys were sent. `focusKnown`: a field reported the keyboard's focus then (a React Native
    /// field grouped with its label reports none, so its silence after says nothing).
    func typed(focusKnown: Bool) {
        guard RealPhone.on else { return }
        self.focusKnown = focusKnown
        keysAt = DispatchTime.now().uptimeNanoseconds
        wentAt = 0
        unfocusedAt = 0
        lastTop = nil
    }

    /// Any other action: nothing to wait for.
    func clear() { keysAt = 0 }

    /// Whether the keyboard is still on its way. `top`: where the last snapshot has it (nil: off the
    /// screen or not there), `focused`: whether a text field has the focus in it. `confirmed`: the
    /// keys have all been played, and the times count from then.
    func pending(top: Int32?, focused: Bool, confirmed: Bool) -> Bool {
        guard keysAt != 0 else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        if !confirmed {
            keysAt = now
            if top == nil && wentAt == 0 { wentAt = now }
            lastTop = top
            return true
        }
        defer { lastTop = top }
        guard let top else {
            if wentAt == 0 { wentAt = now }
            if focused { unfocusedAt = 0 } else if unfocusedAt == 0 { unfocusedAt = now }
            let closed = focusKnown && unfocusedAt != 0 && now - unfocusedAt >= Self.closedNs
            if closed || now - keysAt >= Self.backNs { keysAt = 0 }
            return keysAt != 0
        }
        // Up: at rest once two snapshots have it at the same place, after it went and came back or
        // after the time it would have gone in.
        if top == lastTop && (wentAt != 0 || now - keysAt >= Self.goesNs) { keysAt = 0 }
        return keysAt != 0
    }
}

/// On iOS 27 XCTest gives the elements of a view another process draws (Apple Health's permission
/// sheet) in that view's own coordinates: a sheet 48 points down has everything in it 48 points too
/// high, and taps miss. Such a space starts at a child at 0,0 with exactly its parent's size, where
/// an element of the app's that fills its parent has the parent's origin. Not inside a web view,
/// whose content has the screen's coordinates under the same shape.
enum HostedView {
    static func starts(_ child: CGRect, in parent: CGRect) -> Bool {
        child.minX == 0 && child.minY == 0 && child.width > 0 && child.height > 0 && child.size == parent.size
    }
}

extension Screen {
    /// STEADY (Android's op 28): whether node `index` of the last SCREEN is where that read had it,
    /// its place asked of the app twice, gapMs apart. Status: 0 still, and where the read had it;
    /// 1 it moved, and has come to rest; 2 not known (no such node, or the app does not answer for
    /// it); 3 still moving at the timeout. Main thread.
    func steady(index: Int, gapMs: Int, timeoutMs: Int) -> UInt8 {
        guard let (element, read) = readNode(index), let first = Private.frame(of: element) else { return 2 }
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(max(timeoutMs, 0)) * 1_000_000
        var last = pxRect(first)
        while true {
            Thread.sleep(forTimeInterval: Double(max(gapMs, 1)) / 1000)
            guard let frame = Private.frame(of: element) else { return 2 }
            let now = pxRect(frame)
            if now == last { return Self.near(now, read) ? 0 : 1 }
            last = now
            if DispatchTime.now().uptimeNanoseconds >= end { return 3 }
        }
    }

    /// The same place within a point or two: a snapshot and the app's answer round differently.
    private static func near(_ a: (l: Int32, t: Int32, r: Int32, b: Int32), _ b: (l: Int32, t: Int32, r: Int32, b: Int32)) -> Bool {
        abs(a.l &- b.l) <= 2 && abs(a.t &- b.t) <= 2 && abs(a.r &- b.r) <= 2 && abs(a.b &- b.b) <= 2
    }
}

extension Private {
    /// testmanagerd's openDefaultApplicationForURL:completion: (XCTRunnerDaemonSession). Nil when
    /// this Xcode lacks it; else what went wrong, or nil inside when iOS took the link.
    static func openDefaultApplication(for url: URL) throws -> String?? {
        guard let cls = NSClassFromString("XCTRunnerDaemonSession"),
              let session = (cls as AnyObject).perform(NSSelectorFromString("sharedSession"))?.takeUnretainedValue() as? NSObject
        else { return nil }
        let sel = NSSelectorFromString("openDefaultApplicationForURL:completion:")
        guard session.responds(to: sel) else { return nil }
        typealias Open = @convention(c) (NSObject, Selector, NSURL, @escaping (Bool, NSError?) -> Void) -> Void
        let done = DispatchSemaphore(value: 0)
        var problem: String? = "iOS did not answer within 10 s"
        unsafeBitCast(session.method(for: sel), to: Open.self)(session, sel, url as NSURL) { ok, error in
            problem = ok ? nil : error.map { $0.localizedDescription } ?? "iOS refused the link"
            done.signal()
        }
        _ = done.wait(timeout: .now() + 10)
        return .some(problem)
    }
}
