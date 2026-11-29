package camerashots

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"

// Built from macos.m by build.sh.
foreign import native {
	"../build/macos.o",
	"system:AppKit.framework",
	"system:CoreGraphics.framework",
	"system:ImageIO.framework",
	"system:ScreenCaptureKit.framework",
	"system:UserNotifications.framework",
}

Mac_Callbacks :: struct {
	pair, reset, toggle_clipboard, show, hide, tick, displays_changed: proc "c" (),
	clipboard_enabled:                                                 proc "c" () -> bool,
}

Mac_Screen :: struct {
	display: u32,
	w, h:    i32, // pixels
	scale:   f64, // pixels per point
}

// Top-left pixel coordinates, matching Cell in macos.m.
Mac_Rect :: struct {
	x, y, size: i32,
	white:      bool,
}

@(default_calling_convention = "c", link_prefix = "mac_")
foreign native {
	init_app :: proc(callbacks: ^Mac_Callbacks) ---
	run_app :: proc() ---
	show_alert :: proc(msg: cstring) ---
	open_path :: proc(path: cstring) ---
	lock_instance :: proc(dir, lock_path: cstring) -> c.int ---
	can_capture :: proc() -> bool ---
	request_capture_access :: proc() ---
	post_show :: proc() ---
	post_hide :: proc() ---
	post_captured :: proc() ---
	screens :: proc(out: [^]Mac_Screen, capacity: c.int) -> c.int ---
	clear_overlays :: proc() ---
	add_overlay :: proc(display: u32, scale: f64, rects: [^]Mac_Rect, count: c.int) ---
	show_overlays :: proc(show: bool) ---
	capture :: proc(display: u32, full_w, full_h, x, y, w, h: i32, include_markers, to_clipboard: bool, copied: ^bool, size: ^c.size_t) -> rawptr ---
	free_data :: proc(p: rawptr) ---
}

DATA_PATH :: "%s/%s"

fail :: proc(msg: string) -> ! {
	fmt.eprintln(msg)
	alert(msg)
	os.exit(1)
}

alert :: proc(msg: string) {
	show_alert(strings.clone_to_cstring(msg, context.temp_allocator))
}

open_file :: proc(path: string) {
	open_path(strings.clone_to_cstring(path, context.temp_allocator))
}

post_show_markers :: proc() {post_show()}
post_hide_markers :: proc() {post_hide()}

main :: proc() {
	callbacks := Mac_Callbacks {
		pair = proc "c" () {
			context = runtime.default_context()
			open_pairing_page()
		},
		reset = proc "c" () {
			context = runtime.default_context()
			new_token()
			open_pairing_page()
		},
		toggle_clipboard = proc "c" () {
			sync.atomic_store(&g_copy_to_clipboard, !sync.atomic_load(&g_copy_to_clipboard))
		},
		clipboard_enabled = proc "c" () -> bool {
			return sync.atomic_load(&g_copy_to_clipboard)
		},
		show = proc "c" () {
			context = runtime.default_context()
			apply_id_block()
			set_visible(true)
		},
		hide = proc "c" () {
			context = runtime.default_context()
			set_visible(false)
		},
		tick = proc "c" () {
			context = runtime.default_context()
			if heartbeat_expired() do set_visible(false)
			free_all(context.temp_allocator)
		},
		displays_changed = proc "c" () {
			context = runtime.default_context()
			rebuild_overlays()
		},
	}
	init_app(&callbacks)

	home, found := os.lookup_env("HOME", context.allocator)
	if !found do fail("HOME is not set.")
	g_dir = fmt.aprintf("%s/Library/Application Support/CameraShots", home)
	switch lock_instance(fmt.ctprint(g_dir), fmt.ctprint(data_path("lock"))) {
	case 0:
	case 1:
		fail("CameraShots is already running. Use its menu bar icon.")
	case:
		fail("Could not open the CameraShots data folder.")
	}

	args := parse_args()
	if !args.ok || !load_urls(args) do fail("Set your Tailscale address first:\n\nopen CameraShots.app --args --url https://YOUR-MAC.YOUR-TAILNET.ts.net\n\nAdd --app https://YOUR-SERVER.YOUR-TAILNET.ts.net if phones open the page from another address.")
	load_token()

	rebuild_overlays()
	start_server()
	request_capture_access()
	if PAIR_ON_SETUP && (args.url != "" || args.app != "") do open_pairing_page()
	run_app()
}
