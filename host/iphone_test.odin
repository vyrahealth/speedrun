// Fork: odin test host -define:ANDROID_AGENT=false -define:ODIN_TEST_NAMES=speedrun.iphone_ids,...
package speedrun

import "core:testing"
import "core:time"

@(test)
iphone_ids :: proc(t: ^testing.T) {
	testing.expect(t, iphone_id("00001234-000A1B2C3D4E5F60"))
	testing.expect(t, iphone_id("0123456789abcdef0123456789abcdef01234567"))
	testing.expect(t, !iphone_id("5D1F0C2A-1111-2222-3333-444455556666"), "a simulator's")
	testing.expect(t, !iphone_id("emulator-5554"))
	testing.expect(t, !iphone_id("00001234+000A1B2C3D4E5F60"))
	testing.expect(t, !iphone_id(""))
}

@(test)
iphone_prompts :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, perms: []Env_Pair, text, answer, asks: string, loc := #caller_location) {
		a, k := iphone_prompt_answer(perms, text)
		testing.expect_value(t, a, answer, loc)
		testing.expect_value(t, k, asks, loc)
	}
	all := []Env_Pair{{"all", "allow"}}
	check(t, all, "“App” Would Like to Send You Notifications", "allow", "notifications")
	check(t, all, "“App” Would Like to Access the Camera\nTo photograph a meal", "allow", "camera")
	check(t, {{"all", "allow"}, {"notifications", "deny"}}, "“App” Would Like to Send You Notifications", "deny", "notifications")
	check(t, {{"all", "unset"}}, "“App” Would Like to Send You Notifications", "", "notifications")
	check(t, {{"location", "inuse"}}, "Allow “App” to use your location?", "allow", "location")
	check(t, {{"microphone", "allow"}}, "Allow “App” to access what is said using speech recognition?", "allow", "speech")
	check(t, {{"camera", "allow"}, {"microphone", "deny"}}, "Allow “App” to use your location?", "", "location")
	check(t, {}, "Allow “App” to use your location?", "", "location")
	check(t, {{"location", "inuse"}, {"microphone", "allow"}}, "Allow “App” to access what is said using speech recognition?", "allow", "speech")
	// iOS 17 to 26, then iOS 27.
	check(t, all, "“App” Would Like to Access the Microphone", "allow", "microphone")
	check(t, all, "Allow “App” to access your microphone?", "allow", "microphone")
	check(t, all, "Allow “App” to access your camera?", "allow", "camera")
	check(t, all, "“App” Would Like Full Access to Your Calendar", "allow", "calendar")
	check(t, all, "Allow “App” to add events to your calendar?", "allow", "calendar")
	check(t, all, "“App” Would Like Full Access to Your Reminders", "allow", "reminders")
	check(t, all, "Allow “App” to find Bluetooth devices?", "allow", "bluetooth")
	check(t, all, "Would you like to use “App” with Siri?", "allow", "siri")
	// The second question about the location.
	more :: "Allow “App” to also use your location even when you are not using the app?"
	check(t, {{"location", "always"}}, more, "allow", "location")
	check(t, {{"location", "inuse"}}, more, "deny", "location")
	check(t, all, "Delete this meal?", "", "")
	check(t, all, "Sign in to iCloud", "", "")
}

@(test)
iphone_buttons :: proc(t: ^testing.T) {
	where_ := []string{"Allow Once", "Allow While Using App", "Don’t Allow"}
	testing.expect_value(t, iphone_prompt_button(where_, "allow"), 1)
	testing.expect_value(t, iphone_prompt_button(where_, "deny"), 2)
	notify := []string{"Don't Allow", "Allow"}
	testing.expect_value(t, iphone_prompt_button(notify, "allow"), 1)
	testing.expect_value(t, iphone_prompt_button(notify, "deny"), 0)
	testing.expect_value(t, iphone_prompt_button({"Ask App Not to Track", "Allow"}, "deny"), 0)
	always := []string{"Keep Only While Using", "Change to Always Allow"}
	testing.expect_value(t, iphone_prompt_button(always, "allow"), 1)
	testing.expect_value(t, iphone_prompt_button(always, "deny"), 0)
	testing.expect_value(t, iphone_prompt_button({"Select Photos", "Allow All Photos", "Don’t Allow"}, "allow"), 1)
	testing.expect_value(t, iphone_prompt_button({"Later"}, "allow"), -1)
}

// iOS's own alerts are answered, the app's are left to the flow: the same words in both.
@(test)
iphone_alerts :: proc(t: ^testing.T) {
	node :: proc(depth: u16, class, desc: string, id := "") -> H_Node {
		n: H_Node
		n.depth, n.class, n.desc, n.id = depth, class, desc, id
		return n
	}
	all := []Env_Pair{{"all", "allow"}}
	app := []H_Node{node(0, "Application", "App"), node(1, "Alert", "Could not save to your photo library"), node(2, "Button", "OK")}
	alert, button := iphone_alert(app, all)
	testing.expect_value(t, [2]int{alert, button}, [2]int{-1, -1})
	ios := []H_Node{
		node(0, "Application", " ", "com.apple.springboard"), node(1, "Alert", "Allow “App” to access your camera?"),
		node(2, "StaticText", "For a photo from your photo library"), node(2, "Button", "Don’t Allow"), node(2, "Button", "Allow"),
	}
	alert, button = iphone_alert(ios, all)
	testing.expect_value(t, [2]int{alert, button}, [2]int{1, 4})
	_, button = iphone_alert(ios, {{"all", "allow"}, {"camera", "deny"}})
	testing.expect_value(t, button, 3)
}

// The alert of an app iOS could not verify is closed with Cancel, and nothing else ever is tapped for it.
@(test)
iphone_unverified_alert :: proc(t: ^testing.T) {
	screen :: proc(root, title: string, buttons: ..string) -> []H_Node {
		n := make([dynamic]H_Node, context.temp_allocator)
		add :: proc(n: ^[dynamic]H_Node, depth: u16, class, desc: string, id := "") {
			h: H_Node
			h.depth, h.class, h.desc, h.id = depth, class, desc, id
			append(n, h)
		}
		add(&n, 0, "Application", " ", root)
		add(&n, 1, "Alert", title)
		add(&n, 2, "StaticText", "An Internet connection is required to verify trust of the developer “Apple Development: Jane Doe (ABCDE12345)”. This app will not be available until verified.")
		for b in buttons do add(&n, 2, "Button", b)
		return n[:]
	}
	IOS :: "com.apple.springboard"
	picks :: proc(t: ^testing.T, nodes: []H_Node, want: int, loc := #caller_location) {
		_, button := iphone_alert(nodes, {{"all", "allow"}})
		testing.expect_value(t, button, want, loc)
	}
	picks(t, screen(IOS, "Unable to Verify App", "Cancel"), 3)
	picks(t, screen(IOS, "Unable to Verify App", "Trust", "Cancel"), -1)
	picks(t, screen(IOS, "Unable to Verify App", "Cancel", "Allow"), -1)
	picks(t, screen(IOS, "Unable to Verify App", "Trust"), -1)
	picks(t, screen(IOS, "Unable to Verify App Update", "Cancel"), -1)
	picks(t, screen(IOS, "Untrusted Developer", "Cancel"), -1)
	picks(t, screen("", "Unable to Verify App", "Cancel"), -1) // the app's own
}

// An alert left from before a flow is closed by the button that puts it off; one that decides something,
// a prompt and the app's own are not touched.
@(test)
iphone_left_over_alert :: proc(t: ^testing.T) {
	picks :: proc(t: ^testing.T, want: int, root, title, text: string, buttons: ..string, loc := #caller_location) {
		n := make([dynamic]H_Node, context.temp_allocator)
		for i in 0 ..< 3 + len(buttons) {
			h: H_Node
			switch i {
			case 0: h.class, h.desc, h.id = "Application", " ", root
			case 1: h.depth, h.class, h.desc = 1, "Alert", title
			case 2: h.depth, h.class, h.desc = 2, "StaticText", text
			case: h.depth, h.class, h.desc = 2, "Button", buttons[i - 3]
			}
			append(&n, h)
		}
		_, button := iphone_left_over(n[:])
		testing.expect_value(t, button, want, loc)
	}
	IOS :: "com.apple.springboard"
	picks(t, 4, IOS, "Turn On Location Services to Allow “Maps” to Determine Your Location", "", "Settings", "Cancel")
	picks(t, 3, IOS, "FaceTime App Required", "", "Not Now", "Show in App Store")
	picks(t, -1, IOS, "Low Battery", "10% battery remaining", "Low Power Mode")
	picks(t, -1, IOS, "Untrusted Developer", "", "Cancel")
	picks(t, -1, IOS, "Apple Account Verification", "Enter the password for jane@example.com", "Settings", "Not Now")
	picks(t, -1, IOS, "iOS 27.3 is ready", "", "Install Now", "Later")
	picks(t, -1, IOS, "Allow “App” to access your camera?", "", "Cancel", "Allow")
	picks(t, 4, IOS, "Cellular Data is Turned Off", "An Internet connection is required", "Settings", "Cancel")
	picks(t, -1, IOS, "Bluetooth Pairing Request", "", "Cancel", "Pair")
	picks(t, -1, "", "Log out?", "", "Cancel", "Log out") // the app's own
}

@(test)
iphone_refused_start :: proc(t: ^testing.T) {
	testing.expect_value(t, iphone_refused(false, 0), Iphone_Refused.No)
	testing.expect_value(t, iphone_refused(false, time.Hour), Iphone_Refused.No)
	testing.expect_value(t, iphone_refused(true, 0), Iphone_Refused.Again)
	testing.expect_value(t, iphone_refused(true, 80 * time.Second), Iphone_Refused.Again)
	testing.expect_value(t, iphone_refused(true, IPHONE_VERIFY_WAIT), Iphone_Refused.To_The_End)
}

@(test)
iphone_free_spot :: proc(t: ^testing.T) {
	box :: proc(class, desc: string, l, top, r, b: i32) -> H_Node {
		n: H_Node
		n.class, n.desc, n.left, n.top, n.right, n.bottom = class, desc, l, top, r, b
		return n
	}
	x, y := iphone_drag_start({box("Application", "App", 0, 0, 400, 800), box("StaticText", "Hello", 100, 380, 300, 420)}, 400, 800, 500)
	testing.expect_value(t, [2]i32{x, y}, [2]i32{200, 400}) // text is not pressed
	x, y = iphone_drag_start({box("Application", "App", 0, 0, 400, 800), box("Other", "A meal, 300 kcal", 20, 350, 380, 450)}, 400, 800, 500)
	testing.expect(t, y < 342 || y >= 458, "on the card")
	testing.expect(t, y < 492, "on the keyboard")
	x, y = iphone_drag_start({box("Button", "All of it", 0, 100, 400, 500)}, 400, 800, 500)
	testing.expect(t, y < 92, "on the button")
}

// A list's drag begins on no control that would keep it, and elsewhere once one moved nothing.
@(test)
iphone_list_drag :: proc(t: ^testing.T) {
	box :: proc(class, desc: string, l, top, r, b: i32) -> H_Node {
		n: H_Node
		n.class, n.desc, n.left, n.top, n.right, n.bottom = class, desc, l, top, r, b
		return n
	}
	begins :: proc(t: ^testing.T, nodes: []H_Node, y, to: i32, attempt: int, want: [2]i32, loc := #caller_location) {
		list := [4]i32{nodes[0].left, nodes[0].top, nodes[0].right, nodes[0].bottom}
		x, at := iphone_drag_begins(nodes, list, 200, y, to, attempt)
		testing.expect_value(t, [2]i32{x, at}, want, loc)
	}
	list := box("ScrollView", "", 0, 100, 400, 800)
	segments, card := box("ElementType37", "Sex", 20, 560, 380, 610), box("Button", "A meal", 20, 560, 380, 610)
	begins(t, {list, segments}, 590, 90, 0, {200, 622})
	begins(t, {list, segments}, 500, 90, 0, {200, 500})
	begins(t, {list, card}, 590, 90, 0, {200, 590}) // a list moves under a button
	begins(t, {list, box("ElementType39", "", 0, 0, 400, 900)}, 590, 90, 0, {200, 590}) // controls all over
	// One that moved nothing: not from the same place again, and always inside the list.
	begins(t, {list}, 590, 90, 1, {200, 542})
	begins(t, {list}, 590, 90, 2, {10, 590})
	begins(t, {list}, 590, 90, 3, {200, 590})
	begins(t, {list, box("Button", "All", 20, 100, 380, 800)}, 590, 90, 1, {10, 590})
	begins(t, {box("ScrollView", "", 16, 100, 384, 800), box("Button", "All", 16, 100, 384, 800)}, 590, 90, 1, {26, 590})
	// Gaps that would leave a fifth of the way: a full drag at the edge instead.
	begins(t, {list, box("Button", "A", 20, 300, 380, 800)}, 590, 90, 1, {10, 590})
	// A wheel moved the first drag by more than that already: the second is not the first again.
	begins(t, {list, box("ElementType39", "", 0, 550, 400, 630)}, 590, 90, 0, {200, 638})
	begins(t, {list, box("ElementType39", "", 0, 550, 400, 630)}, 590, 90, 1, {200, 686})
	// A switch at the left edge is not begun on either.
	begins(t, {list, box("Switch", "", 0, 570, 60, 610)}, 590, 90, 2, {10, 558})
	// A date picker fills a short sheet's list: below it a drag down would have no way left to go.
	begins(t, {box("ScrollView", "", 0, 600, 400, 844), box("ElementType51", "", 0, 600, 400, 790)}, 673, 760, 0, {200, 673})
}

// What is UIKit's is held longer: its switches, and what is in its bars. Not a button over a bar, by its
// element, nor one at a point.
@(test)
iphone_uikit_controls :: proc(t: ^testing.T) {
	box :: proc(parent: int, class: string, l, top, r, b: i32) -> H_Node {
		n: H_Node
		n.parent, n.class, n.left, n.top, n.right, n.bottom = parent, class, l, top, r, b
		return n
	}
	screen := []H_Node {
		box(-1, "Application", 0, 0, 400, 900), // 0
		box(0, "TabBar", 0, 813, 400, 900), box(1, "Other", 20, 813, 320, 875), box(2, "Button", 240, 817, 319, 871), // 3: a tab
		box(0, "Switch", 318, 450, 381, 478), // 4
		box(0, "Button", 20, 500, 380, 550), // 5: a React Native button
		box(0, "Button", 20, 830, 120, 860), // 6: another, over the bar
		box(0, "ElementType37", 20, 600, 380, 640), // 7
	}
	for want, k in ([]bool{false, false, true, true, true, false, false, true}) do testing.expectf(t, iphone_uikit(screen, k) == want, "node %d", k)
	testing.expect_value(t, iphone_at(screen, 279, 844), 3)
	testing.expect_value(t, iphone_at(screen, 60, 845), 6)
	testing.expect_value(t, iphone_at(screen, 200, 520), 5)
	testing.expect_value(t, iphone_at(screen, 200, 300), 0)
}

// A list inside a page that moves nothing: the page's own drag after it begins outside it.
@(test)
iphone_list_in_a_page :: proc(t: ^testing.T) {
	nodes := make([]H_Node, 5)
	defer delete(nodes)
	place :: proc(n: ^H_Node, parent: int, class: string, l, top, r, b: i32) {
		n.parent, n.class, n.left, n.top, n.right, n.bottom = parent, class, l, top, r, b
	}
	place(&nodes[0], -1, "Application", 0, 0, 400, 900)
	place(&nodes[1], 0, "ScrollView", 0, 100, 400, 1200)
	place(&nodes[2], 1, "ScrollView", 0, 0, 0, 0) // a wrapper that says no frame
	place(&nodes[3], 2, "Other", 0, 300, 400, 700)
	place(&nodes[4], 3, "ScrollView", 20, 300, 380, 700)
	area :: proc(t: ^testing.T, nodes: []H_Node, out: int, dir: Swipe_Dir, want: [4]i32, loc := #caller_location) {
		testing.expect_value(t, iphone_drag_area(nodes, 4, out, 200, 400, 900, dir), want, loc)
	}
	area(t, nodes, 0, .Up, {20, 300, 380, 700})
	area(t, nodes, 1, .Up, {0, 700, 400, 860})
	area(t, nodes, 1, .Down, {0, 100, 400, 300})
	area(t, nodes, 2, .Up, {20, 300, 380, 700})
	nodes[4].bottom = 1000 // nothing of the page shows below it
	area(t, nodes, 1, .Up, {20, 300, 380, 900})
}

// An element at the list's end is taken where it is after two drags that moved nothing, not while the
// list still loads or glides. (That a tap has to reach it: dev/regressions/iphone.py.)
@(test)
iphone_not_centred :: proc(t: ^testing.T) {
	after :: proc(drags: ..[2]bool) -> bool { // {same, empty}
		n := 0
		for d in drags do n = iphone_unmoved(n, d[0], d[1])
		return n >= IPHONE_END
	}
	testing.expect(t, after({true, false}, {true, false}), "at its end")
	testing.expect(t, !after({true, false}), "one drag")
	testing.expect(t, !after({true, false}, {false, false}), "rows came, or it moved")
	testing.expect(t, !after({true, false}, {false, false}, {true, false}), "one since it moved")
	testing.expect(t, !after({true, true}, {true, true}), "no text yet")
}

// A group of rows nearly as high as its list is brought in whole; one that is higher is not tried.
@(test)
iphone_tall_element :: proc(t: ^testing.T) {
	nodes := make([]H_Node, 3)
	defer delete(nodes)
	nodes[0].parent, nodes[0].class, nodes[0].bottom = -1, "Application", 900
	nodes[1].parent, nodes[1].class, nodes[1].top, nodes[1].bottom = 0, "ScrollView", 100, 920
	nodes[2].parent, nodes[2].class = 1, "Other"
	testing.expect_value(t, fit_margin(nodes, 2, 720, 34, 900), 34)
	testing.expect_value(t, fit_margin(nodes, 2, 760, 34, 900), 20)
	testing.expect_value(t, fit_margin(nodes, 2, 800, 34, 900), -1)
	testing.expect_value(t, fit_margin(nodes, 2, 900, 34, 900), -1)
	testing.expect_value(t, fit_margin(nodes, 1, 720, 34, 900), -1) // in no list
}
