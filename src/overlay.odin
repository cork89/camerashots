package camerashots

import "core:sync"

// Test builds can capture the markers to check detection.
TEST_CAPTURE_MARKERS :: #config(TEST_CAPTURE_MARKERS, false)

// Sizes in 96-dpi units; scaled per monitor so markers look the same size.
CELL :: 8 // one marker module
MODULES :: 8 // 6 payload + black border
SPACING :: 320

Monitor :: struct {
	x, y, w, h: i32, // virtual-desktop physical pixels
	dpi:        u32, // 96 = 100% scale
	native:     Native_Monitor, // HWND on Windows, display ID on macOS
}

Marker :: struct {
	id, monitor: int,
	x, y, cell:  i32, // monitor-local top-left of the black square
}

// Layout is written on the UI thread and read by server threads.
g_layout_lock: sync.Mutex
g_monitors: [dynamic]Monitor
g_markers: [dynamic]Marker
g_layout_version: int
g_visible: bool // UI thread only

// Lays out markers, growing the spacing until all IDs fit in the dictionary.
place_markers :: proc() {
	for spacing: i32 = SPACING;; spacing += 40 {
		clear(&g_markers)
		for m, mi in g_monitors {
			cell := max(i32(4), CELL * i32(m.dpi) / 96)
			step := spacing * i32(m.dpi) / 96
			outer := cell * (MODULES + 2) // includes white quiet zone
			cols := max(i32(2), (m.w + step / 2) / step + 1)
			rows := max(i32(2), (m.h + step / 2) / step + 1)
			for r in 0 ..< rows {
				for c in 0 ..< cols {
					append(&g_markers, Marker {
						id      = len(g_markers),
						monitor = mi,
						x       = c * (m.w - outer) / (cols - 1) + cell,
						y       = r * (m.h - outer) / (rows - 1) + cell,
						cell    = cell,
					})
				}
			}
		}
		if len(g_markers) <= len(MARKER_CODES) do return
	}
}
