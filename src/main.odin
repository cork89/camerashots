package camerashots

import "core:crypto"
import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

HEARTBEAT_TIMEOUT_MS :: 6000

PAIR_ON_SETUP :: #config(PAIR_ON_SETUP, true)

g_last_heartbeat: i64 // atomic, now_ms(); 0 means stopped
g_copy_to_clipboard := #config(CLIPBOARD, true) // atomic
g_token: string // written on the UI thread; guarded by g_token_lock
g_token_lock: sync.Mutex
g_dir: string
g_url: string // e.g. https://my-pc.my-tailnet.ts.net

// Monotonic.
now_ms :: proc() -> i64 {
	return time.tick_now()._nsec / 1e6
}

heartbeat_expired :: proc() -> bool {
	return now_ms() - sync.atomic_load(&g_last_heartbeat) > HEARTBEAT_TIMEOUT_MS
}

data_path :: proc(name: string) -> string {
	return fmt.tprintf(DATA_PATH, g_dir, name)
}

url_arg :: proc() -> string {
	if len(os.args) == 3 && os.args[1] == "--url" do return os.args[2]
	return ""
}

// Saves or loads the HTTPS address phones use. Returns false if it isn't a usable URL.
load_url :: proc(arg: string) -> bool {
	path := data_path("url")
	url := arg
	if url == "" {
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil do return false
		url = string(data)
	}
	url = strings.trim_right(strings.trim_space(url), "/")
	local := strings.has_prefix(url, "http://127.0.0.1:") // testing in a browser on this PC
	if !local && !strings.has_prefix(url, "https://") do return false
	host := url[strings.index(url, "://") + 3:]
	if host == "" do return false
	for c in host {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '-', ':':
		case:
			return false
		}
	}
	g_url = strings.clone(url)
	if arg != "" && os.write_entire_file(path, g_url) != nil do fail("Could not save the address.")
	return true
}

token_path :: proc() -> string {
	return data_path("token")
}

new_token :: proc() {
	raw: [24]byte
	crypto.rand_bytes(raw[:])
	b: strings.Builder
	strings.builder_init(&b)
	for v in raw do fmt.sbprintf(&b, "%02x", v)
	sync.lock(&g_token_lock)
	g_token = strings.to_string(b)
	sync.unlock(&g_token_lock)
	if os.write_entire_file(token_path(), g_token) != nil do fail("Could not save the pairing token.")
}

load_token :: proc() {
	data, err := os.read_entire_file(token_path(), context.allocator)
	if err == nil && len(data) == 48 {
		g_token = string(data)
	} else {
		new_token()
	}
}

// The QR page is a local file, so the token is never served over the network.
open_pairing_page :: proc() {
	page := string(#load("../web/pair.html"))
	page, _ = strings.replace_all(page, "/*QRCODE_JS*/", string(#load("../web/qrcode.js")), context.temp_allocator)
	icon, _ := base64.encode(transmute([]byte)string(ICON), allocator = context.temp_allocator)
	page, _ = strings.replace_all(page, "__ICON__", icon, context.temp_allocator)
	page, _ = strings.replace_all(page, "__TOKEN__", g_token, context.temp_allocator)
	page, _ = strings.replace_all(page, "__URL__", g_url, context.temp_allocator)
	path := data_path("pair.html")
	if os.write_entire_file(path, page) != nil {
		alert("Could not write the pairing page.")
		return
	}
	open_file(path)
}
