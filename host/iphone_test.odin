// Fork: odin test host -define:ANDROID_AGENT=false -define:ODIN_TEST_NAMES=speedrun.iphone_ids,...
package speedrun

import "core:testing"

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
	testing.expect_value(t, iphone_prompt_button({"Later"}, "allow"), -1)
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
