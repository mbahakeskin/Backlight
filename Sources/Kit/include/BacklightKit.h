// The part of Backlight that stays for as long as the app runs (the shell). Everything else is the core, a library
// that an update replaces while the app is running: the new one is loaded beside the old, and the windows and pages
// are handed over to it (Handover.swift).
//
// What lives here is only what has to outlive a core: the classes of the objects that are handed over. They hold
// state and ask their `hooks`, an object of the core's, for behaviour. Changing anything in this folder or in
// Sources/Shell means raising BL_SHELL, and that update restarts the app as updates did before.
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import "Catch.h"


NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BLPageEvent) {
    BLPageMouseMoved, BLPageMouseEntered, BLPageMouseExited, BLPageMouseDown, BLPageMouseUp, BLPageRightMouseDown,
    BLPageCursorUpdate, BLPageKeyDown, BLPageKeyUp, BLPageScrollWheel,
};

@class BLPageView, BLWindow;

@protocol BLPageHooks <NSObject>
/// An event for the page. `next` hands it to WebKit; not calling it keeps it from the page.
- (void)page:(BLPageView *)view event:(NSEvent *)event kind:(BLPageEvent)kind next:(void (^)(NSEvent *))next;
/// Returns what was made of a key equivalent; `next` asks WebKit.
- (BOOL)page:(BLPageView *)view keyEquivalent:(NSEvent *)event next:(BOOL (^)(NSEvent *))next;
/// Before the view is taken out of its superview.
- (void)pageLeaving:(BLPageView *)view;
@optional
- (void)page:(BLPageView *)view willOpenMenu:(NSMenu *)menu event:(NSEvent *)event;
- (void)pageMovedToWindow:(BLPageView *)view;
@end

/// A page's web view.
@interface BLPageView : WKWebView
@property (nonatomic, strong, nullable) id<BLPageHooks> hooks;
/// WebKit's own scroll, past the hooks.
- (void)scrollByEvent:(NSEvent *)event;
/// WebKit told the pointer has left, past the hooks.
- (void)leaveByEvent:(NSEvent *)event;
@end

@protocol BLWindowHooks <NSObject>
- (void)window:(BLWindow *)window edgeToEdgeChanged:(BOOL)edgeToEdge;
- (void)windowLevelChanged:(BLWindow *)window;
- (void)window:(BLWindow *)window send:(NSEvent *)event next:(void (^)(NSEvent *))next;
- (void)window:(BLWindow *)window performCloseNext:(void (^)(void))next;
- (void)window:(BLWindow *)window toggleFullScreenNext:(void (^)(void))next;
- (BOOL)window:(BLWindow *)window validate:(NSMenuItem *)item next:(BOOL (^)(void))next;
@end

/// The browser's window.
@interface BLWindow : NSWindow
@property (nonatomic, strong, nullable) id<BLWindowHooks> hooks;
/// Backlight's own full screen.
@property (nonatomic) BOOL edgeToEdge;
/// The style mask it had before its corners were squared (0 when they are not).
@property (nonatomic) NSWindowStyleMask titledStyle;
@end

/// The window on the desktop Backlight's own full screen is on.
@interface BLAnchorWindow : NSWindow
@property (nonatomic, copy, nullable) void (^asked)(void);
@end

/// A tab as AppleScript sees it: what it was when asked.
@interface BLScriptTab : NSObject
- (instancetype)initWithURL:(NSString *)url name:(NSString *)name index:(NSInteger)index window:(nullable NSWindow *)window;
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly, copy) NSString *name;
@end

NS_ASSUME_NONNULL_END
