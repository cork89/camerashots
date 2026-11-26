package camerashots

import "core:c"

// A reason captures cannot work right now, or "".
capture_blocked :: proc() -> string {
	return "" if can_capture() else "Allow Screen Recording on the Mac, then quit and reopen CameraShots."
}

// Captures a rectangle in monitor pixels. Returns PNG bytes.
capture_png :: proc(mon: Monitor, x, y, w, h: i32, to_clipboard: bool) -> (png: [dynamic]byte, copied: bool, ok: bool) {
	size: c.size_t
	data := capture(mon.native, mon.w, mon.h, x, y, w, h, TEST_CAPTURE_MARKERS, to_clipboard, &copied, &size)
	if data == nil do return
	defer free_data(data)
	append(&png, ..([^]byte)(data)[:size])
	ok = true
	return
}
