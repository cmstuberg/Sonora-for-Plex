/* SNSheetView: menus drawn in the window, as Plexamp has them: the page dims and a dark
 * panel rises from the bottom, with the item's name on top, a row per choice (an icon,
 * the name, a line under it if the item has a tool tip), and Close. Submenus open in the
 * same panel, with a back arrow. It shows an ordinary NSMenu, so the code that builds
 * menus stays as it was, and a choice is sent like a menu's (action to target, the item
 * as sender). A menu whose first item is disabled and has no action uses it as the title.
 * Click outside or press Esc to close; arrows and Return work; it scrolls when long. */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

@class SNScroller;

@interface SNSheetView : NSView {
    CALayer      *dim, *panel, *clip, *content, *hilite, *backBtn, *rule;
    CATextLayer  *title, *closeLabel;
    NSMutableArray *menus;          /* the menu shown, then any submenus opened */
    NSMutableArray *rows;           /* NSMenuItems in the order shown (separators too) */
    float        *rowY, *rowH;
    int           nrows, hover;
    float         scroll, listH, docH, panelW, panelH;
    SNScroller   *bar;
    BOOL          closing;
    NSTextField  *field;            /* askText: a line to type into */
    id            previous;         /* who had the keys before it showed */
    id            fieldTarget;
    SEL           fieldAction;
}
+ (SNSheetView *)showMenu:(NSMenu *)m in:(NSView *)root;
/* A line of text to type: Return sends action to target with the string. */
+ (SNSheetView *)askText:(NSString *)title in:(NSView *)root target:(id)t action:(SEL)a;
+ (SNSheetView *)askText:(NSString *)title in:(NSView *)root target:(id)t action:(SEL)a secure:(BOOL)secure;
+ (SNSheetView *)current;           /* the one showing, if any */
- (void)dismiss;
@end
