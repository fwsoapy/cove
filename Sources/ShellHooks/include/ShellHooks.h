#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// How much of a browser window belongs to Cove instead of the engine, in points.
@interface CoveInsets : NSObject
@property CGFloat top, left, right, bottom;
/// Height of the engine's own tab strip and toolbar. They are laid out above the visible page area.
@property CGFloat hidden;
/// Height of the band that holds the window buttons.
@property CGFloat titlebar;
@end

/// The engine loaded its window classes and they are the ones Cove knows.
extern BOOL CoveHooksInstalled;
CoveInsets *CoveInsetsFor(NSWindow *w);
BOOL CoveIsBrowserWindow(NSWindow *w);
/// Lays the engine's view out again after the insets changed.
void CoveRelayout(NSWindow *w);
/// The page view that is showing in a window, or nil.
NSView *_Nullable CovePageView(NSWindow *w);
/// The engine's window objects: uniqueID is the same number as chrome.windows uses.
NSDictionary<NSString *, NSWindow *> *CoveBrowserWindows(void);
/// Called just before a browser window appears. Implemented by the Swift half of the shell.
void CoveWindowWillShow(void *window);
/// Called on the main queue once the app is running. Implemented by the Swift half of the shell.
void CoveShellStart(void);
NS_ASSUME_NONNULL_END
