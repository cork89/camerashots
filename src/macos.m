// AppKit and ScreenCaptureKit parts of the macOS app. See main_darwin.odin for the other side.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <UserNotifications/UserNotifications.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>

typedef struct {
	void (*pair)(void), (*reset)(void), (*toggle_clipboard)(void), (*show)(void), (*hide)(void), (*tick)(void), (*displays_changed)(void);
	bool (*clipboard_enabled)(void);
} Callbacks;

typedef struct {
	uint32_t display;
	int32_t w, h;
	double scale;
} Screen;

typedef struct {
	int32_t x, y, size;
	bool white;
} Cell;

static Callbacks g_callbacks;
static NSMutableDictionary<NSNumber *, NSWindow *> *g_overlays; // main thread only, keyed by display ID

// ---- Marker windows ----

@interface MarkerView : NSView
@property NSData *cells;
@property double scale;
@end

@implementation MarkerView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
	CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
	CGContextSetShouldAntialias(ctx, false);
	const Cell *cells = self.cells.bytes;
	for (NSUInteger i = 0; i < self.cells.length / sizeof(Cell); i++) {
		Cell c = cells[i];
		CGContextSetGrayFillColor(ctx, c.white ? 1 : 0, 1);
		CGContextFillRect(ctx, CGRectMake(c.x / self.scale, c.y / self.scale, c.size / self.scale, c.size / self.scale));
	}
}
@end

@interface MarkerWindow : NSPanel
@end

@implementation MarkerWindow
- (BOOL)canBecomeKeyWindow { return NO; }
// Cover the menu bar too, instead of being pushed below it.
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen *)screen { return frame; }
@end

static uint32_t display_id(NSScreen *s) {
	return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}

int mac_screens(Screen *out, int capacity) {
	int n = 0;
	for (NSScreen *s in NSScreen.screens) {
		if (n == capacity) break;
		double scale = s.backingScaleFactor;
		out[n++] = (Screen){display_id(s), (int32_t)lround(s.frame.size.width * scale), (int32_t)lround(s.frame.size.height * scale), scale};
	}
	return n;
}

void mac_clear_overlays(void) {
	@autoreleasepool {
		for (NSWindow *w in g_overlays.allValues) [w close];
		[g_overlays removeAllObjects];
	}
}

void mac_add_overlay(uint32_t display, double scale, const Cell *cells, int count) {
	@autoreleasepool {
		for (NSScreen *s in NSScreen.screens) {
			if (display_id(s) != display) continue;
			MarkerWindow *w = [[MarkerWindow alloc] initWithContentRect:s.frame
				styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
				backing:NSBackingStoreBuffered defer:NO];
			w.releasedWhenClosed = NO;
			w.hidesOnDeactivate = NO;
			w.opaque = NO;
			w.backgroundColor = NSColor.clearColor;
			w.hasShadow = NO;
			w.ignoresMouseEvents = YES;
			w.animationBehavior = NSWindowAnimationBehaviorNone;
			w.level = NSScreenSaverWindowLevel;
			w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
				NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorFullScreenAuxiliary;
			MarkerView *view = [MarkerView new];
			view.cells = [NSData dataWithBytes:cells length:count * sizeof(Cell)];
			view.scale = scale;
			w.contentView = view;
			[w setFrame:s.frame display:NO];
			g_overlays[@(display)] = w;
		}
	}
}

void mac_show_overlays(bool show) {
	@autoreleasepool {
		for (NSWindow *w in g_overlays.allValues) {
			if (show) [w orderFrontRegardless];
			else [w orderOut:nil];
		}
	}
}

// ---- Capture ----

static bool copy_png(NSData *png) {
	__block bool ok = false;
	dispatch_sync(dispatch_get_main_queue(), ^{
		[NSPasteboard.generalPasteboard clearContents];
		ok = [NSPasteboard.generalPasteboard setData:png forType:NSPasteboardTypePNG];
	});
	return ok;
}

// Called from a server thread. Returns malloc'd PNG bytes or NULL.
void *mac_capture(uint32_t display, int32_t full_w, int32_t full_h, int32_t x, int32_t y, int32_t w, int32_t h,
                  bool include_markers, bool to_clipboard, bool *copied, size_t *size) {
	@autoreleasepool {
		NSMutableSet<NSNumber *> *hide = [NSMutableSet set];
		dispatch_sync(dispatch_get_main_queue(), ^{
			if (include_markers) return;
			for (NSWindow *o in g_overlays.allValues) {
				if (o.visible) [hide addObject:@(o.windowNumber)];
			}
		});

		__block CGImageRef image = NULL; // only touched after the wait succeeds
		dispatch_semaphore_t done = dispatch_semaphore_create(0);
		[SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO
			completionHandler:^(SCShareableContent *content, NSError *error) {
			SCDisplay *target = nil;
			for (SCDisplay *d in content.displays) if (d.displayID == display) target = d;
			NSMutableArray<SCWindow *> *excluded = [NSMutableArray array];
			for (SCWindow *win in content.windows) if ([hide containsObject:@(win.windowID)]) [excluded addObject:win];
			// Fail rather than return a shot with markers in it.
			if (!target || excluded.count != hide.count) {
				NSLog(@"CameraShots: capture setup failed: %@", error);
				dispatch_semaphore_signal(done);
				return;
			}
			// Capture the whole display at native size and crop, so nothing is resampled.
			SCStreamConfiguration *config = [SCStreamConfiguration new];
			config.width = full_w;
			config.height = full_h;
			config.showsCursor = NO;
			config.captureResolution = SCCaptureResolutionBest;
			config.colorSpaceName = kCGColorSpaceSRGB;
			SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:target excludingWindows:excluded];
			[SCScreenshotManager captureImageWithFilter:filter configuration:config
				completionHandler:^(CGImageRef full, NSError *captureError) {
				if (full) image = CGImageCreateWithImageInRect(full, CGRectMake(x, y, w, h));
				else NSLog(@"CameraShots: capture failed: %@", captureError);
				dispatch_semaphore_signal(done);
			}];
		}];
		if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0 || !image) return NULL;

		bool right_size = CGImageGetWidth(image) == (size_t)w && CGImageGetHeight(image) == (size_t)h;
		NSMutableData *png = [NSMutableData data];
		CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
		bool ok = false;
		if (dest) {
			CGImageDestinationAddImage(dest, image, NULL);
			ok = CGImageDestinationFinalize(dest) && right_size;
			CFRelease(dest);
		}
		CGImageRelease(image);
		if (!ok) return NULL;
		if (to_clipboard) *copied = copy_png(png);
		void *out = malloc(png.length);
		if (!out) return NULL;
		memcpy(out, png.bytes, png.length);
		*size = png.length;
		return out;
	}
}

void mac_free_data(void *p) { free(p); }

// macOS only tells a process about a new grant after it restarts.
bool mac_can_capture(void) { return CGPreflightScreenCaptureAccess(); }

// Shows the system prompt the first time.
void mac_request_capture_access(void) {
	if (!CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
}

// ---- Menu bar app ----

@interface App : NSObject <NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate>
@property NSStatusItem *item;
@property NSMenuItem *clipboardItem;
@property id activity;
@property NSTimer *timer;
@property NSUInteger flashes;
@end

static App *g_app;

@implementation App
- (void)setIcon:(NSString *)symbol {
	self.item.button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"CameraShots"];
}

- (void)setUp {
	self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
	[self setIcon:@"camera.viewfinder"];
	self.item.button.toolTip = @"CameraShots";
	NSMenu *menu = [NSMenu new];
	menu.delegate = self;
	[menu addItemWithTitle:@"Pair phone..." action:@selector(pair:) keyEquivalent:@""].target = self;
	[menu addItemWithTitle:@"Reset pairing" action:@selector(reset:) keyEquivalent:@""].target = self;
	self.clipboardItem = [menu addItemWithTitle:@"Copy shots to clipboard" action:@selector(toggleClipboard:) keyEquivalent:@""];
	self.clipboardItem.target = self;
	[menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@""].target = NSApp;
	self.item.menu = menu;

	// Keep serving at full speed in the background, but let the Mac sleep.
	self.activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
		reason:@"Answering the phone"];
	self.timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { g_callbacks.tick(); }];
	[NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(displaysChanged:)
		name:NSApplicationDidChangeScreenParametersNotification object:nil];

	if (NSBundle.mainBundle.bundleIdentifier) { // UserNotifications throws outside an app bundle
		UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
		center.delegate = self;
		[center requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL granted, NSError *error) {
			if (error) NSLog(@"CameraShots: notifications: %@", error);
		}];
	}
}

- (void)pair:(id)sender { g_callbacks.pair(); }
- (void)reset:(id)sender { g_callbacks.reset(); }
- (void)toggleClipboard:(id)sender { g_callbacks.toggle_clipboard(); }
- (void)displaysChanged:(NSNotification *)n { g_callbacks.displays_changed(); }
- (void)menuWillOpen:(NSMenu *)menu {
	self.clipboardItem.state = g_callbacks.clipboard_enabled() ? NSControlStateValueOn : NSControlStateValueOff;
}

// Makes every capture visible on the Mac, so a leaked token can't be used silently.
// The icon changes too, in case notifications are off.
- (void)captured {
	NSUInteger flash = ++self.flashes;
	[self setIcon:@"camera.fill"];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		if (flash == self.flashes) [self setIcon:@"camera.viewfinder"];
	});
	if (!NSBundle.mainBundle.bundleIdentifier) return;
	UNMutableNotificationContent *content = [UNMutableNotificationContent new];
	content.title = @"Screenshot taken";
	content.body = @"Not you? Choose Reset pairing in the CameraShots menu.";
	[UNUserNotificationCenter.currentNotificationCenter
		addNotificationRequest:[UNNotificationRequest requestWithIdentifier:@"capture" content:content trigger:nil]
		withCompletionHandler:nil];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))handler {
	handler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList);
}
@end

void mac_init_app(const Callbacks *callbacks) {
	@autoreleasepool {
		signal(SIGPIPE, SIG_IGN); // a phone hanging up must not end the app
		g_callbacks = *callbacks;
		g_overlays = [NSMutableDictionary dictionary];
		[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
	}
}

void mac_run_app(void) {
	@autoreleasepool {
		g_app = [App new];
		NSApp.delegate = g_app;
		[g_app setUp];
	}
	[NSApp run];
}

// 0 = ok, 1 = already running, 2 = error. The lock lasts until the process exits.
int mac_lock_instance(const char *dir, const char *lock_path) {
	@autoreleasepool {
		// Private, because it holds the token.
		NSDictionary *attrs = @{NSFilePosixPermissions : @0700};
		if (![NSFileManager.defaultManager createDirectoryAtPath:@(dir) withIntermediateDirectories:YES attributes:attrs error:nil]) return 2;
		int fd = open(lock_path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
		if (fd < 0) return 2;
		if (flock(fd, LOCK_EX | LOCK_NB) == 0) return 0;
		return errno == EWOULDBLOCK ? 1 : 2;
	}
}

void mac_show_alert(const char *msg) {
	@autoreleasepool {
		[NSApp activateIgnoringOtherApps:YES];
		NSAlert *a = [NSAlert new];
		a.messageText = @"CameraShots";
		a.informativeText = @(msg);
		[a runModal];
	}
}

void mac_open_path(const char *path) {
	@autoreleasepool {
		[NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:@(path)]];
	}
}

// Called from server threads; the work happens on the main thread.
void mac_post_show(void) { dispatch_async(dispatch_get_main_queue(), ^{ g_callbacks.show(); }); }
void mac_post_hide(void) { dispatch_async(dispatch_get_main_queue(), ^{ g_callbacks.hide(); }); }
void mac_post_captured(void) { dispatch_async(dispatch_get_main_queue(), ^{ [g_app captured]; }); }
