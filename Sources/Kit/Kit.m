#import "BacklightKit.h"

@implementation BLPageView
- (void)deliver:(NSEvent *)event kind:(BLPageEvent)kind next:(void (^)(NSEvent *))next {
    if (self.hooks) [self.hooks page:self event:event kind:kind next:next]; else next(event);
}
#define BL_EVENT(name, what) \
    - (void)name:(NSEvent *)event { [self deliver:event kind:what next:^(NSEvent *e) { [super name:e]; }]; }
BL_EVENT(mouseMoved, BLPageMouseMoved)
BL_EVENT(mouseEntered, BLPageMouseEntered)
BL_EVENT(mouseExited, BLPageMouseExited)
BL_EVENT(mouseDown, BLPageMouseDown)
BL_EVENT(mouseUp, BLPageMouseUp)
BL_EVENT(rightMouseDown, BLPageRightMouseDown)
BL_EVENT(cursorUpdate, BLPageCursorUpdate)
BL_EVENT(keyDown, BLPageKeyDown)
BL_EVENT(keyUp, BLPageKeyUp)
BL_EVENT(scrollWheel, BLPageScrollWheel)
#undef BL_EVENT
- (void)scrollByEvent:(NSEvent *)event { [super scrollWheel:event]; }
- (void)leaveByEvent:(NSEvent *)event { [super mouseExited:event]; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (!self.hooks) return [super performKeyEquivalent:event];
    return [self.hooks page:self keyEquivalent:event next:^BOOL(NSEvent *e) { return [super performKeyEquivalent:e]; }];
}
- (void)removeFromSuperview {
    [self.hooks pageLeaving:self];
    [super removeFromSuperview];
}
- (void)willOpenMenu:(NSMenu *)menu withEvent:(NSEvent *)event {
    [super willOpenMenu:menu withEvent:event];
    if ([self.hooks respondsToSelector:@selector(page:willOpenMenu:event:)]) [self.hooks page:self willOpenMenu:menu event:event];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if ([self.hooks respondsToSelector:@selector(pageMovedToWindow:)]) [self.hooks pageMovedToWindow:self];
}
@end

@implementation BLWindow
- (void)setEdgeToEdge:(BOOL)edgeToEdge {
    if (_edgeToEdge == edgeToEdge) return;
    _edgeToEdge = edgeToEdge;
    [self.hooks window:self edgeToEdgeChanged:edgeToEdge];
}
- (void)setLevel:(NSWindowLevel)level {
    [super setLevel:level];
    [self.hooks windowLevelChanged:self];
}
- (void)sendEvent:(NSEvent *)event {
    if (self.hooks) [self.hooks window:self send:event next:^(NSEvent *e) { [super sendEvent:e]; }]; else [super sendEvent:event];
}
// Without a title bar a window would no longer take the keyboard.
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (void)performClose:(id)sender {
    if (self.hooks) [self.hooks window:self performCloseNext:^{ [super performClose:sender]; }]; else [super performClose:sender];
}
- (void)toggleFullScreen:(id)sender {
    if (self.hooks) [self.hooks window:self toggleFullScreenNext:^{ [super toggleFullScreen:sender]; }]; else [super toggleFullScreen:sender];
}
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen {
    return self.edgeToEdge ? frameRect : [super constrainFrameRect:frameRect toScreen:screen];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    BOOL (^next)(void) = ^BOOL { return [super validateMenuItem:item]; };
    return self.hooks ? [self.hooks window:self validate:item next:next] : next();
}
@end

@implementation BLAnchorWindow
// Over the whole screen, the menu bar's row too, until macOS takes it into full screen (SpaceAnchor.swift).
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen { return frameRect; }
- (void)toggleFullScreen:(id)sender {
    if (sender != nil && self.asked) self.asked(); else [super toggleFullScreen:sender];
}
@end

@implementation BLScriptTab {
    NSInteger _index;
    __weak NSWindow *_window;
}
- (instancetype)initWithURL:(NSString *)url name:(NSString *)name index:(NSInteger)index window:(NSWindow *)window {
    if ((self = [super init])) { _url = [url copy]; _name = [name copy]; _index = index; _window = window; }
    return self;
}
- (NSScriptObjectSpecifier *)objectSpecifier {
    NSScriptObjectSpecifier *container = _window.objectSpecifier;
    NSScriptClassDescription *description = container.keyClassDescription;
    if (!description) return nil;
    return [[NSIndexSpecifier alloc] initWithContainerClassDescription:description containerSpecifier:container key:@"scriptTabs" index:_index];
}
@end
