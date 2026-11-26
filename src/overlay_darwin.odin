package camerashots

import "core:c"
import "core:sync"

Native_Monitor :: u32 // CGDirectDisplayID

rebuild_overlays :: proc() {
	sync.lock(&g_layout_lock)
	defer sync.unlock(&g_layout_lock)
	clear_overlays()
	clear(&g_monitors)
	list: [32]Mac_Screen
	for s in list[:screens(raw_data(list[:]), c.int(len(list)))] {
		append(&g_monitors, Monitor{w = s.w, h = s.h, dpi = u32(96 * s.scale), native = s.display})
	}
	g_layout_version += 1
	g_visible = false // the next heartbeat shows the new windows
	if len(g_monitors) == 0 { // e.g. asleep with the lid closed
		clear(&g_markers)
		return
	}
	place_markers()

	rects := make([dynamic]Mac_Rect)
	defer delete(rects)
	for m, mi in g_monitors {
		clear(&rects)
		for k in g_markers {
			if k.monitor != mi do continue
			append(&rects, Mac_Rect{k.x - k.cell, k.y - k.cell, k.cell * (MODULES + 2), true})
			append(&rects, Mac_Rect{k.x, k.y, k.cell * MODULES, false})
			code := MARKER_CODES[k.id]
			for bit in 0 ..< 36 {
				if (code >> uint(35 - bit)) & 1 == 0 do continue
				append(&rects, Mac_Rect{k.x + i32(bit % 6 + 1) * k.cell, k.y + i32(bit / 6 + 1) * k.cell, k.cell, true})
			}
		}
		add_overlay(m.native, list[mi].scale, raw_data(rects), c.int(len(rects)))
	}
}

set_visible :: proc(show: bool) {
	if show == g_visible do return
	g_visible = show
	show_overlays(show)
}
