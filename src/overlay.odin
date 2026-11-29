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

// Each computer uses its own block of marker IDs so the phone can tell them apart.
// The phone picks the blocks and sends them with each heartbeat.
g_wanted_ids: int // atomic, start << 16 | count; written by server threads
g_ids := len(MARKER_CODES) // UI thread only; the block the current layout uses

id_block :: proc(start, count: int) -> int {
	return start << 16 | count
}

// UI thread. Lays the markers out again if the phone asked for a different block.
apply_id_block :: proc() {
	want := sync.atomic_load(&g_wanted_ids)
	if want == 0 do want = id_block(0, len(MARKER_CODES))
	if want == g_ids do return
	g_ids = want
	rebuild_overlays()
}

// Lays out markers, growing the spacing until all IDs fit in the block.
place_markers :: proc() {
	start, count := g_ids >> 16, g_ids & 0xffff
	for spacing: i32 = SPACING;; spacing += 40 {
		clear(&g_markers)
		smallest := true // every monitor already has the minimum 2 x 2
		for m, mi in g_monitors {
			cell := max(i32(4), CELL * i32(m.dpi) / 96)
			step := spacing * i32(m.dpi) / 96
			outer := cell * (MODULES + 2) // includes white quiet zone
			cols := max(i32(2), (m.w + step / 2) / step + 1)
			rows := max(i32(2), (m.h + step / 2) / step + 1)
			if cols * rows > 4 do smallest = false
			for r in 0 ..< rows {
				for c in 0 ..< cols {
					append(&g_markers, Marker {
						id      = start + len(g_markers),
						monitor = mi,
						x       = c * (m.w - outer) / (cols - 1) + cell,
						y       = r * (m.h - outer) / (rows - 1) + cell,
						cell    = cell,
					})
				}
			}
		}
		if len(g_markers) <= count do return
		if smallest { // too many monitors for the block; fall back to the whole dictionary
			for &k, i in g_markers do k.id = i
			if len(g_markers) > len(MARKER_CODES) do resize(&g_markers, len(MARKER_CODES))
			return
		}
	}
}
