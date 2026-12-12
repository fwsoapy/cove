// Runs inside the engine's browser process. It never draws: it only moves the engine's own tab strip and
// toolbar out of sight by telling the engine that its content area is taller than what the window shows.
// Every class and method is checked first. If an engine update renamed one, nothing is changed and the
// engine's own interface stays.
#import "include/ShellHooks.h"
#import <objc/message.h>
#import <objc/runtime.h>

@implementation CoveInsets
@end

BOOL CoveHooksInstalled;
static Class browserWindow, contentViewClass;
static char insetsKey;
/// True while the engine converts an event: it then works out the position from the view instead of the window.
static BOOL converting;

BOOL CoveIsBrowserWindow(NSWindow *w) { return browserWindow && [w isKindOfClass:browserWindow]; }

CoveInsets *CoveInsetsFor(NSWindow *w) {
  CoveInsets *i = objc_getAssociatedObject(w, &insetsKey);
  if (!i) {
    i = [CoveInsets new];
    i.top = 52; i.left = i.right = i.bottom = 8; i.hidden = 87; i.titlebar = 44;
    objc_setAssociatedObject(w, &insetsKey, i, OBJC_ASSOCIATION_RETAIN);
  }
  return i;
}

/// Replaces or adds the method on this class only and returns what it did before.
static IMP swap(Class c, SEL s, IMP new) {
  Method m = class_getInstanceMethod(c, s);
  IMP old = method_getImplementation(m);
  class_replaceMethod(c, s, new, method_getTypeEncoding(m));
  return old;
}

static NSRect (*oldContentRect)(id, SEL, NSRect);
static NSRect contentRect(NSWindow *self, SEL s, NSRect f) {
  NSRect r = oldContentRect(self, s, f);
  CoveInsets *i = CoveInsetsFor(self);
  return NSMakeRect(r.origin.x + i.left, r.origin.y + i.bottom, MAX(1, r.size.width - i.left - i.right),
                    MAX(1, r.size.height - i.bottom - i.top + i.hidden));
}

static NSRect (*oldFrameRect)(id, SEL, NSRect);
static NSRect frameRect(NSWindow *self, SEL s, NSRect c) {
  CoveInsets *i = CoveInsetsFor(self);
  return oldFrameRect(self, s, NSMakeRect(c.origin.x - i.left, c.origin.y - i.bottom, c.size.width + i.left + i.right,
                                          c.size.height + i.bottom + i.top - i.hidden));
}

static NSView *(*oldContentView)(id, SEL);
static NSView *contentView(NSWindow *self, SEL s) { return converting ? nil : oldContentView(self, s); }

static BOOL isRoot(NSView *v) { return CoveIsBrowserWindow(v.window) && oldContentView(v.window, @selector(contentView)) == v; }

static void (*oldSetOrigin)(id, SEL, NSPoint);
static void setOrigin(NSView *self, SEL s, NSPoint p) {
  if (isRoot(self)) { CoveInsets *i = CoveInsetsFor(self.window); p = NSMakePoint(i.left, i.bottom); }
  oldSetOrigin(self, s, p);
}

static void (*oldAdjust)(id, SEL, void *, NSEvent *);
static void adjust(NSView *self, SEL s, void *event, NSEvent *native) {
  converting = isRoot(self);
  oldAdjust(self, s, event, native);
  converting = NO;
}

static NSView *(*oldHitTest)(id, SEL, NSPoint);
static NSView *hitTest(NSView *self, SEL s, NSPoint p) {
  if (!isRoot(self)) return oldHitTest(self, s, p);
  // The engine reads x as if the view started at the window's edge. Let it classify the point with its own x,
  // then find the view at the real place.
  NSView *hit = oldHitTest(self, s, NSMakePoint(p.x - CoveInsetsFor(self.window).left, p.y));
  if (hit == self) return self;
  struct objc_super up = {self, class_getSuperclass(contentViewClass)};
  return ((NSView *(*)(struct objc_super *, SEL, NSPoint))objc_msgSendSuper)(&up, s, p);
}

static CGFloat (*oldTitlebar)(id, SEL);
static CGFloat titlebar(NSView *self, SEL s) {
  return CoveIsBrowserWindow(self.window) && !(self.window.styleMask & NSWindowStyleMaskFullScreen)
             ? CoveInsetsFor(self.window).titlebar : oldTitlebar(self, s);
}

static void (*oldOrder)(id, SEL, NSWindowOrderingMode, NSInteger);
static void order(NSWindow *self, SEL s, NSWindowOrderingMode m, NSInteger other) {
  if (m != NSWindowOut && !self.visible) CoveWindowWillShow((__bridge void *)self);
  oldOrder(self, s, m, other);
}

static void install(void) {
  if (browserWindow) return;
  Class w = objc_getClass("BrowserNativeWidgetWindow"), v = objc_getClass("BridgedContentView"), f = objc_getClass("BrowserWindowFrame");
  if (!w || !v || !f) return;
  SEL adjustSel = NSSelectorFromString(@"adjustUiEventLocation:fromNativeEvent:"), bar = NSSelectorFromString(@"_titlebarHeight");
  if (!class_getInstanceMethod(v, adjustSel) || !class_getInstanceMethod(f, bar)) return;
  browserWindow = w;
  contentViewClass = v;
  oldContentView = (void *)swap(w, @selector(contentView), (IMP)contentView);
  oldContentRect = (void *)swap(w, @selector(contentRectForFrameRect:), (IMP)contentRect);
  oldFrameRect = (void *)swap(w, @selector(frameRectForContentRect:), (IMP)frameRect);
  oldSetOrigin = (void *)swap(v, @selector(setFrameOrigin:), (IMP)setOrigin);
  oldAdjust = (void *)swap(v, adjustSel, (IMP)adjust);
  oldHitTest = (void *)swap(v, @selector(hitTest:), (IMP)hitTest);
  oldTitlebar = (void *)swap(f, bar, (IMP)titlebar);
  oldOrder = (void *)swap(w, @selector(orderWindow:relativeTo:), (IMP)order);
  CoveHooksInstalled = YES;
}

void CoveRelayout(NSWindow *w) {
  if (!CoveHooksInstalled) return;
  NSView *v = oldContentView(w, @selector(contentView));
  [v setFrameOrigin:NSZeroPoint];
  [v setFrameSize:NSZeroSize];  // The engine replaces this with the size from contentRectForFrameRect.
}

static void collect(NSView *v, Class c, NSMutableArray *out) {
  for (NSView *s in v.subviews) {
    if (s.hidden) continue;
    if ([s isKindOfClass:c]) [out addObject:s]; else collect(s, c, out);
  }
}

NSView *CovePageView(NSWindow *w) {
  Class c = objc_getClass("WebContentsViewCocoa");
  if (!c) return nil;
  NSMutableArray<NSView *> *all = [NSMutableArray array];
  collect(oldContentView(w, @selector(contentView)), c, all);
  NSView *best;
  for (NSView *v in all) if (v.frame.size.width * v.frame.size.height > best.frame.size.width * best.frame.size.height) best = v;
  return best;
}

NSDictionary<NSString *, NSWindow *> *CoveBrowserWindows(void) {
  NSMutableDictionary *out = [NSMutableDictionary dictionary];
  SEL all = NSSelectorFromString(@"appleScriptWindows");
  if (![NSApp respondsToSelector:all]) return out;
  for (id o in ((NSArray * (*)(id, SEL)) objc_msgSend)(NSApp, all)) {
    NSString *n = [o valueForKey:@"uniqueID"];
    NSWindow *w = [o valueForKey:@"nativeHandle"];
    if (n && w) out[n.description] = w;
  }
  return out;
}

__attribute__((constructor)) static void start(void) {
  install();
  // Loaded from the main queue, so windows the engine made already get the new layout too.
  if (CoveHooksInstalled) dispatch_async(dispatch_get_main_queue(), ^{
    for (NSWindow *w in NSApp.windows) if (CoveIsBrowserWindow(w)) CoveRelayout(w);
    CoveShellStart();
  });
}
