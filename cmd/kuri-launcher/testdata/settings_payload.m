#import "settings_darwin.h"
#import "bookmarks_darwin.h"
#import "popover_darwin.h"
#import "shortcuts_darwin.h"
#import "statusitem_darwin.h"
#import <ServiceManagement/ServiceManagement.h>
#import <objc/runtime.h>

#include <string.h>

#define require(condition) do { if (!(condition)) { fprintf(stderr, "Line %d: %s\n", __LINE__, #condition); abort(); } } while (0)

@interface KuriSettings (PayloadFixture)
- (void)toggle:(NSButton *)sender;
- (void)addLoginItemToSection:(NSStackView *)section;
- (void)changeContext:(NSSwitch *)sender;
- (void)saveServer:(id)sender;
- (void)saveForward:(id)sender;
- (void)saveLogs:(id)sender;
- (void)chooseLogDirectory:(id)sender;
- (void)confirmClose:(BOOL)quit;
- (void)showLogs:(id)sender;
- (void)openLogDirectory:(id)sender;
- (void)renderStyles:(NSDictionary *)server;
- (void)openTransferDialog:(BOOL)importing keepingSelection:(NSArray *)selection;
- (void)updateControls;
- (NSArray *)selectedTransferFields;
- (void)selectAllTransfer:(id)sender;
- (void)deselectAllTransfer:(id)sender;
- (void)closeDialog:(id)sender;
- (void)openAlias:(NSButton *)sender;
- (void)saveAlias:(id)sender;
- (void)selectTab:(NSString *)identifier;
@end

@interface TransferFixtureSettings : KuriSettings
@end

@implementation TransferFixtureSettings
- (void)showDialog { [self updateControls]; }
@end

@interface KuriSettingsWindow : NSWindow
@end

@interface ShortcutFixtureWindow : KuriSettingsWindow
@property(nonatomic) BOOL closePressed;
@end

@implementation ShortcutFixtureWindow
- (BOOL)isKeyWindow { return YES; }
- (void)performClose:(id)sender { self.closePressed = YES; }
@end

@interface KuriStatus : NSObject <NSMenuDelegate>
- (void)buildRightMenu;
@property(nonatomic, readonly) NSMenu *rightMenu;
@end

@interface FixtureControl : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic) NSControlStateValue state;
@property(nonatomic, copy) NSString *stringValue;
@property(nonatomic, getter=isEnabled) BOOL enabled;
@end

@implementation FixtureControl
- (void)dealloc {
    [_identifier release];
    [_stringValue release];
    [super dealloc];
}
@end

static NSString *caseName;
static BOOL openedLoginItems;
static NSDictionary *bookmarkRequest;
static uint64_t bookmarkSequence;
static uint64_t canceledBookmarkSequence;
static NSUInteger canceledBookmarkRequests;
static NSString *openedLogFile;
static NSURL *openedLogDirectory;
static NSURL *chosenLogDirectory;
static NSModalResponse logModalResponse;

static BOOL captureLogTask(NSTask *task, SEL selector, NSError **error) {
    require([task.executableURL.path isEqual:@"/usr/bin/open"] && [task.arguments.firstObject isEqual:@"-t"]);
    openedLogFile = [[task.arguments lastObject] copy];
    return YES;
}

static BOOL captureLogDirectory(NSWorkspace *workspace, SEL selector, NSURL *url) {
    openedLogDirectory = [url retain];
    return YES;
}

static void completeLogDirectoryPanel(NSOpenPanel *panel, SEL selector, NSWindow *window, void (^completion)(NSModalResponse)) {
    require(panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection);
    completion(logModalResponse);
}

static NSURL *logPanelURL(NSOpenPanel *panel, SEL selector) { return chosenLogDirectory; }

static void completeLogCloseAlert(NSAlert *alert, SEL selector, NSWindow *window, void (^completion)(NSModalResponse)) {
    require([alert.buttons.firstObject.title isEqual:@"Save All"]);
    require([alert.buttons[1].title isEqual:@"Discard Changes"] && [alert.buttons[2].title isEqual:@"Cancel"]);
    completion(logModalResponse);
}

static NSStackView *settingsTabSections(NSTabView *tabs, NSString *name) {
    NSScrollView *scroll = (NSScrollView *)[tabs tabViewItemAtIndex:[tabs indexOfTabViewItemWithIdentifier:name]].view;
    return (NSStackView *)scroll.documentView.subviews.firstObject;
}

static NSEvent *windowKeyEvent(NSWindow *window, NSString *characters, unsigned short key, NSEventModifierFlags modifiers) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:modifiers
        timestamp:0 windowNumber:window.windowNumber context:nil characters:characters charactersIgnoringModifiers:characters
        isARepeat:NO keyCode:key];
}

static NSEvent *keyEvent(NSString *characters, unsigned short key, NSEventModifierFlags modifiers) {
    return windowKeyEvent(nil, characters, key, modifiers);
}

static void moveMenuPointer(KuriPopover *menu, NSView *view, NSPoint point) {
    NSEvent *move = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:[view convertPoint:point toView:nil]
        modifierFlags:0 timestamp:0 windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0];
    [menu performSelector:@selector(mouseMoved:) withObject:move];
}

static void hoverMenuRow(KuriPopover *menu, NSView *row) {
    moveMenuPointer(menu, row, NSMakePoint(NSMidX(row.bounds), NSMidY(row.bounds)));
}

static BOOL highlighted(NSButton *row) { return [[row valueForKey:@"showsHighlight"] boolValue]; }

static NSPoint fixtureCursor;
static NSPoint fixtureMouseLocation(id receiver, SEL command) { return fixtureCursor; }

static NSPasteboard *fixtureClipboard;
static NSPasteboard *fixtureGeneralPasteboard(id receiver, SEL selector) { return fixtureClipboard; }

static IMP beginFixtureClipboard(void) {
    fixtureClipboard = [[NSPasteboard pasteboardWithUniqueName] retain];
    return method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)),
        (IMP)fixtureGeneralPasteboard);
}

static void endFixtureClipboard(IMP original) {
    method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)), original);
    [fixtureClipboard releaseGlobally];
    [fixtureClipboard release];
    fixtureClipboard = nil;
}

static void checkEditingShortcuts(NSTextField *field, NSString *value, BOOL korean) {
    require(field.enabled && [field.window makeFirstResponder:field]);
    NSTextView *editor = (NSTextView *)field.currentEditor;
    require(editor && field.window.firstResponder == editor);
    [editor setSelectedRange:NSMakeRange(0, editor.string.length)];
    [editor insertText:value replacementRange:editor.selectedRange];
    editor.selectedRange = NSMakeRange(value.length, 0);
    [NSApp sendEvent:windowKeyEvent(field.window, korean ? @"\u3141" : @"a", 0, NSEventModifierFlagCommand)];
    require(NSEqualRanges(editor.selectedRange, NSMakeRange(0, value.length)));
    [fixtureClipboard clearContents];
    [NSApp sendEvent:windowKeyEvent(field.window, korean ? @"\u314A" : @"c", 8, NSEventModifierFlagCommand)];
    require([[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:value]);
    require([editor.string isEqual:value]);
    [fixtureClipboard clearContents];
    [NSApp sendEvent:windowKeyEvent(field.window, korean ? @"\u314C" : @"x", 7, NSEventModifierFlagCommand)];
    require(!editor.string.length && [[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:value]);
    [NSApp sendEvent:windowKeyEvent(field.window, korean ? @"\u314D" : @"v", 9, NSEventModifierFlagCommand)];
    require([editor.string isEqual:value]);
}

static void captureLoginItemsOpen(id receiver, SEL selector) {
    openedLoginItems = YES;
}

void kuriGoSettingsRequest(char *edit) {
    if (!caseName || !edit) abort();
    printf("%s\t%s\n", caseName.UTF8String, edit);
}

void kuriGoBookmarkRequest(char *request, uint64_t sequence) {
    [bookmarkRequest release];
    NSData *data = [NSData dataWithBytes:request length:strlen(request)];
    bookmarkRequest = [[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] retain];
    bookmarkSequence = sequence;
}

void kuriGoCancelBookmarkRequest(uint64_t sequence) {
    canceledBookmarkSequence = sequence;
    ++canceledBookmarkRequests;
}

static void replyToBookmarkRequest(uint64_t sequence, NSString *operation, NSDictionary *reply) {
    if (operation && ![bookmarkRequest[@"operation"] isEqualToString:operation]) abort();
    NSData *data = [NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL];
    NSString *json = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    kuriRenderBookmarks(json.UTF8String, sequence);
}

@interface KuriBookmarkSettings (Fixture)
- (void)openEditor:(id)sender;
- (void)choose:(NSString *)choice forField:(NSInteger)field;
- (void)removeItem:(id)sender;
@end

// AppKit gives the dialog a field editor even without a foreground test session.
static NSWindow *fixtureKeyWindow;
static BOOL (*originalIsKeyWindow)(NSWindow *, SEL);
static BOOL fixtureIsKeyWindow(NSWindow *window, SEL command) {
    return window == fixtureKeyWindow || originalIsKeyWindow(window, command);
}

@interface FixtureBookmarkClick : NSTableView
@property(nonatomic) NSInteger row;
@end

@implementation FixtureBookmarkClick
- (NSInteger)clickedRow { return self.row; }
@end

@interface FixtureBookmarkDrag : NSObject
@property(nonatomic, assign) id draggingSource;
@property(nonatomic, retain) NSPasteboard *draggingPasteboard;
@end

@implementation FixtureBookmarkDrag
- (void)dealloc {
    [_draggingPasteboard release];
    [super dealloc];
}
@end

@interface KuriBookmarkChoices : NSObject
- (void)filter:(NSString *)query;
@end

@interface FixtureShownPopover : NSPopover
@end

@implementation FixtureShownPopover
- (BOOL)isShown { return YES; }
@end

@interface KuriPopover (BookmarkMenuFixture)
- (void)showBookmarks:(id)sender;
- (void)focusBookmarks:(id)sender;
- (void)closeBookmarks;
- (void)showRecent:(id)sender;
- (void)closeRecent;
- (NSEvent *)handleKey:(NSEvent *)event;
@end

@interface KuriBookmarkMenuView : NSView
- (void)filter;
- (void)copyRow:(NSInteger)position pasteboard:(NSPasteboard *)pasteboard;
@end

static void runEventsFor(NSTimeInterval seconds) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static void checkCopyFeedback(NSButton *row, NSString *title, NSString *url) {
    require([row.title isEqual:title]);
    [NSApp sendAction:row.action to:row.target from:row];
    require([row.title isEqual:@"Copied"] && [[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:url]);
    runEventsFor(0.23);
    require([row.title isEqual:@"Copied"]);
    [NSApp sendAction:row.action to:row.target from:row];
    runEventsFor(0.33);
    require([row.title isEqual:@"Copied"]);
    runEventsFor(0.36);
    require([row.title isEqual:title]);
}

void kuriGoAction(int action) { abort(); }
void kuriGoReady(void) { abort(); }
void kuriGoVisible(int visible) { abort(); }

static FixtureControl *text(NSString *value) {
    FixtureControl *control = [[[FixtureControl alloc] init] autorelease];
    control.stringValue = value;
    return control;
}

static void renderStyleLabels(KuriSettings *settings) {
    [NSApplication sharedApplication];
    NSButton *style = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    style.font = [NSFont systemFontOfSize:13];
    [settings setValue:@{@"explicit_port": style} forKey:@"styles"];
    for (NSDictionary *server in @[
        @{@"domain": @"kuri.localhost", @"port": @80, @"domain_styles": @{@"explicit_port": @YES}},
        @{@"domain": @"example.test", @"port": @8081, @"domain_styles": @{@"explicit_port": @NO}}
    ]) {
        [settings renderStyles:server];
        printf("%s\t%s\t%s\t%ld\n", style.attributedTitle.string.UTF8String,
               style.toolTip.UTF8String, style.accessibilityLabel.UTF8String, (long)style.state);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        KuriSettings *settings = [[[KuriSettings alloc] initWithWindow:nil] autorelease];
        if (argc == 2 && !strcmp(argv[1], "bookmark-menu")) {
            [NSApplication sharedApplication];
            KuriPopover *controller = [[[KuriPopover alloc] init] autorelease];
            NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(90, 100, 346, 250)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO] autorelease];
            window.contentView = controller.view;
            [controller setValue:[[[FixtureShownPopover alloc] init] autorelease] forKey:@"popover"];
            [controller applyView:@{@"known": @NO}];
            NSButton *bookmarks = [controller valueForKey:@"bookmarkButton"], *recent = [controller valueForKey:@"recentButton"];
            if (!bookmarks.enabled || recent.enabled || NSMaxY(bookmarks.frame) != NSMinY(recent.frame)) abort();
            hoverMenuRow(controller, bookmarks);
            NSPanel *panel = [controller valueForKey:@"bookmarkPanel"];
            if (!panel.isVisible || ![[bookmarks valueForKey:@"submenuOpen"] boolValue]) abort();
            NSString *url = @"http://web.api.namespace.live.kuri.localhost:8081";
            NSArray *services = @[
                @{@"id": @"first", @"name": @"Alpha Shared", @"context": @"ctx", @"namespace": @"namespace", @"service": @"api",
                    @"port_name": @"web", @"label": @"web.api.namespace.live", @"url": url},
                @{@"id": @"second", @"name": @"Beta Shared \uD55C\uAE00", @"context": @"Other", @"namespace": @"default", @"service": @"invoices",
                    @"label": @"invoices.default.other", @"unavailable": @"Different kubeconfig"},
                @{@"id": @"third", @"context": @"Other", @"namespace": @"default", @"service": @"index",
                    @"label": @"index.default.other", @"url": @"http://index.default.other.kuri.localhost"},
            ];
            replyToBookmarkRequest(bookmarkSequence, @"menu", @{@"rows": services});
            KuriBookmarkMenuView *menu = [controller valueForKey:@"bookmarkMenu"];
            NSSearchField *search = [menu valueForKey:@"search"];
            if (![search.placeholderString isEqual:@"Search..."]) abort();
            NSView *separator = [menu valueForKey:@"separator"];
            NSScrollView *list = [menu valueForKey:@"list"];
            [menu layoutSubtreeIfNeeded];
            if (NSMaxY(search.frame) >= NSMinY(separator.frame) || NSMaxY(separator.frame) >= NSMinY(list.frame)) abort();
            [controller focusBookmarks:nil];
            if (panel.firstResponder != search && panel.firstResponder != search.currentEditor) abort();
            NSDictionary *queries = @{@"ALPHA": @[@"first"], @"CTX": @[@"first"], @"NAMESPACE": @[@"first"],
                @"API": @[@"first"], @"WEB": @[@"first"], @"LIVE": @[@"first"], @"shared": @[@"first", @"second"], @"\uD55C\uAE00": @[@"second"],
                @"not present": @[]};
            for (NSString *query in queries) {
                search.stringValue = query;
                [menu performSelector:@selector(controlTextDidChange:) withObject:
                    [NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
                if (![[[menu valueForKey:@"visibleRows"] valueForKey:@"id"] isEqual:queries[query]]) abort();
            }
            search.stringValue = @"";
            [menu filter];
            [menu layoutSubtreeIfNeeded];
            NSTableView *table = [menu valueForKey:@"table"];
            NSButton *first = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
            NSButton *second = [table viewAtColumn:0 row:1 makeIfNecessary:YES];
            NSButton *third = [table viewAtColumn:0 row:2 makeIfNecessary:YES];
            if (![first.title isEqual:@"Alpha Shared (web.api.namespace.live)"] ||
                second.enabled || ![third.title isEqual:@"(index.default.other)"]) abort();
            NSColor *secondary = [first.attributedTitle attribute:NSForegroundColorAttributeName
                atIndex:first.title.length - 1 effectiveRange:NULL];
            if (![secondary isEqual:NSColor.secondaryLabelColor]) abort();
            NSPasteboard *clipboard = [NSPasteboard pasteboardWithUniqueName];
            [menu copyRow:0 pasteboard:clipboard];
            if (![first.title isEqual:@"Copied"] || ![[clipboard stringForType:NSPasteboardTypeString] isEqual:url]) abort();
            search.stringValue = @"invoices";
            [menu filter];
            [menu layoutSubtreeIfNeeded];
            NSButton *filtered = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
            if ([filtered.title isEqual:@"Copied"] || filtered.enabled) abort();
            search.stringValue = @"";
            [menu filter];
            [menu layoutSubtreeIfNeeded];
            first = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
            if (![first.title isEqual:@"Copied"]) abort();
            runEventsFor(0.70);
            if (![first.title isEqual:@"Alpha Shared (web.api.namespace.live)"]) abort();
            if ([table rowForView:first] != 0) abort();
            NSMutableArray *many = [NSMutableArray arrayWithArray:services];
            for (NSUInteger i = 3; i < 1000; ++i) {
                NSString *name = [NSString stringWithFormat:@"Item %lu", (unsigned long)i];
                [many addObject:@{@"id": name, @"name": name, @"label": @"api.default.live", @"url": url}];
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:KuriBookmarksDidChange object:nil];
            replyToBookmarkRequest(bookmarkSequence, @"menu", @{@"rows": many});
            search.stringValue = @"Item";
            [menu filter];
            [menu layoutSubtreeIfNeeded];
            if (table.numberOfRows != 997 || [table viewAtColumn:0 row:900 makeIfNecessary:NO]) abort();
            [table scrollRowToVisible:996];
            [table layoutSubtreeIfNeeded];
            NSButton *last = [table viewAtColumn:0 row:996 makeIfNecessary:YES];
            if (![last.title isEqual:@"Item 999 (api.default.live)"]) abort();
            [clipboard releaseGlobally];

            NSRect usable = NSMakeRect(0, 0, 1200, 800);
            NSRect left = NSMakeRect(100, 550, 346, 240), right = NSMakeRect(820, 550, 346, 240);
            NSSize size = NSMakeSize(340, 285);
            if (NSMinX(kuriServiceMenuFrame(left, left, usable, size)) <= NSMaxX(left) ||
                NSMaxX(kuriServiceMenuFrame(right, right, usable, size)) >= NSMinX(right)) abort();
            [controller applyView:@{@"known": @YES, @"mode": @"stopped", @"recent_available": @YES}];
            [controller showRecent:nil];
            if (panel.isVisible || ![[controller valueForKey:@"recentPanel"] isVisible]) abort();
            [controller showBookmarks:nil];
            if (!panel.isVisible || [[controller valueForKey:@"recentPanel"] isVisible]) abort();
            replyToBookmarkRequest(bookmarkSequence, @"menu", @{@"error": @"Could not read bookmarks."});
            NSTextField *status = [menu valueForKey:@"status"];
            if (status.hidden || ![status.stringValue isEqual:@"Could not read bookmarks."]) abort();
            [controller closeBookmarks];
            puts("ok");
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "copy-feedback")) {
            [NSApplication sharedApplication];
            IMP originalClipboard = beginFixtureClipboard();
            KuriPopover *controller = [[[KuriPopover alloc] init] autorelease];
            NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(90, 100, 346, 250)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO] autorelease];
            window.contentView = controller.view;
            [controller setValue:[[[FixtureShownPopover alloc] init] autorelease] forKey:@"popover"];
            NSString *url = @"http://api.default.prod.kuri.localhost/v1/status";
            NSString *otherURL = @"http://web.default.prod.kuri.localhost";
            NSArray *rows = @[
                @{@"id": @"one", @"name": @"API", @"label": @"api.default.prod", @"url": url},
                @{@"id": @"two", @"name": @"Web", @"label": @"web.default.prod", @"url": otherURL},
                @{@"id": @"unavailable", @"label": @"old.default.prod"}
            ];
            [controller applyView:@{@"known": @YES, @"mode": @"stopped", @"recent_available": @YES, @"rows": rows}];
            hoverMenuRow(controller, [controller valueForKey:@"recentButton"]);
            NSPanel *recentPanel = [controller valueForKey:@"recentPanel"];
            NSButton *recentRow = [[controller valueForKey:@"rowButtons"] objectForKey:@"one"];
            checkCopyFeedback(recentRow, @"api.default.prod", url);
            [fixtureClipboard clearContents];
            [controller handleKey:windowKeyEvent(recentPanel, @"\uf701", 125, 0)];
            [recentRow mouseEntered:nil];
            [controller handleKey:windowKeyEvent(recentPanel, @"\r", 36, 0)];
            require([recentRow.title isEqual:@"Copied"] && [[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:url]);
            NSDictionary *recentRows = [controller valueForKey:@"rowButtons"];
            [recentRows[@"two"] mouseEntered:nil];
            [fixtureClipboard clearContents];
            [controller handleKey:windowKeyEvent(window, @"\r", 36, 0)];
            require([[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:otherURL]);
            [controller handleKey:windowKeyEvent(recentPanel, @"\uf700", 126, 0)];
            [recentRows[@"unavailable"] mouseEntered:nil];
            [fixtureClipboard clearContents];
            [controller handleKey:windowKeyEvent(recentPanel, @"\r", 36, 0)];
            require([[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:url]);

            hoverMenuRow(controller, [controller valueForKey:@"bookmarkButton"]);
            NSPanel *bookmarkPanel = [controller valueForKey:@"bookmarkPanel"];
            replyToBookmarkRequest(bookmarkSequence, @"menu", @{@"rows": rows});
            KuriBookmarkMenuView *menu = [controller valueForKey:@"bookmarkMenu"];
            [menu layoutSubtreeIfNeeded];
            NSTableView *table = [menu valueForKey:@"table"];
            NSButton *bookmarkRow = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
            checkCopyFeedback(bookmarkRow, @"API (api.default.prod)", url);
            [fixtureClipboard clearContents];
            [controller handleKey:windowKeyEvent(bookmarkPanel, @"\uf701", 125, 0)];
            [bookmarkRow mouseEntered:nil];
            [controller handleKey:windowKeyEvent(bookmarkPanel, @"\r", 36, 0)];
            require([bookmarkRow.title isEqual:@"Copied"] && [[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:url]);
            NSButton *otherBookmark = [table viewAtColumn:0 row:1 makeIfNecessary:YES];
            [otherBookmark mouseEntered:nil];
            [fixtureClipboard clearContents];
            [controller handleKey:windowKeyEvent(window, @"\r", 36, 0)];
            require([[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:otherURL]);
            [controller handleKey:windowKeyEvent(bookmarkPanel, @"\uf700", 126, 0)];
            [[table viewAtColumn:0 row:2 makeIfNecessary:YES] mouseEntered:nil];
            [fixtureClipboard clearContents];
            [controller handleKey:windowKeyEvent(bookmarkPanel, @"\r", 36, 0)];
            require([[fixtureClipboard stringForType:NSPasteboardTypeString] isEqual:url]);
            [controller closeBookmarks];
            [controller closeRecent];
            endFixtureClipboard(originalClipboard);
            puts("ok");
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "menu-hover")) {
            [NSApplication sharedApplication];
            KuriPopover *controller = [[[KuriPopover alloc] init] autorelease];
            NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(90, 100, 346, 250)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO] autorelease];
            window.contentView = controller.view;
            [controller setValue:[[[FixtureShownPopover alloc] init] autorelease] forKey:@"popover"];
            NSArray *rows = @[
                @{@"id": @"one", @"name": @"API", @"label": @"api.default.prod", @"url": @"http://api.localhost"},
                @{@"id": @"two", @"name": @"Web", @"label": @"web.default.prod", @"url": @"http://web.localhost"}
            ];
            [controller applyView:@{@"known": @YES, @"mode": @"stopped", @"recent_available": @YES, @"rows": rows}];
            NSButton *bookmarksButton = [controller valueForKey:@"bookmarkButton"];
            NSButton *recent = [controller valueForKey:@"recentButton"];
            NSButton *settingsButton = [controller valueForKey:@"settingsButton"];
            NSButton *quit = [controller valueForKey:@"quitButton"];
            require((controller.view.trackingAreas.firstObject.options & NSTrackingMouseMoved) != 0);
            hoverMenuRow(controller, bookmarksButton);
            NSPanel *bookmarkPanel = [controller valueForKey:@"bookmarkPanel"];
            require(bookmarkPanel.isVisible && highlighted(bookmarksButton) && !highlighted(recent));
            require(bookmarkPanel.animationBehavior == NSWindowAnimationBehaviorNone);
            uint64_t staleBookmarks = bookmarkSequence;

            hoverMenuRow(controller, recent);
            NSPanel *recentPanel = [controller valueForKey:@"recentPanel"];
            require(recentPanel.isVisible && !bookmarkPanel.isVisible && highlighted(recent) && !highlighted(bookmarksButton));
            require(recentPanel.animationBehavior == NSWindowAnimationBehaviorNone);
            NSDictionary *recentRows = [controller valueForKey:@"rowButtons"];
            [recentRows[@"one"] mouseEntered:nil];
            [recentRows[@"two"] mouseEntered:nil];
            require(!highlighted(recentRows[@"one"]) && highlighted(recentRows[@"two"]));
            hoverMenuRow(controller, settingsButton);
            require(!recentPanel.isVisible && highlighted(settingsButton) && !highlighted(recent));
            hoverMenuRow(controller, quit);
            require(highlighted(quit) && !highlighted(settingsButton));

            hoverMenuRow(controller, bookmarksButton);
            require(bookmarkPanel.isVisible && highlighted(bookmarksButton) && !highlighted(quit));
            KuriBookmarkMenuView *bookmarks = [controller valueForKey:@"bookmarkMenu"];
            replyToBookmarkRequest(staleBookmarks, nil, @{@"error": @"Old request"});
            require([[[bookmarks valueForKey:@"status"] stringValue] isEqual:@"Loading bookmarks..."]);
            replyToBookmarkRequest(bookmarkSequence, @"menu", @{@"rows": rows});
            [bookmarks layoutSubtreeIfNeeded];
            NSTableView *table = [bookmarks valueForKey:@"table"];
            NSButton *first = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
            NSButton *second = [table viewAtColumn:0 row:1 makeIfNecessary:YES];
            [first mouseEntered:nil];
            [second mouseEntered:nil];
            require(!highlighted(first) && highlighted(second));

            Method cursorMethod = class_getClassMethod(NSEvent.class, @selector(mouseLocation));
            IMP cursor = method_setImplementation(cursorMethod, (IMP)fixtureMouseLocation);
            fixtureCursor = NSMakePoint(NSMidX(bookmarkPanel.frame), NSMidY(bookmarkPanel.frame));
            moveMenuPointer(controller, controller.view, NSMakePoint(0, 5));
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.20]];
            require(bookmarkPanel.isVisible && highlighted(bookmarksButton));
            hoverMenuRow(controller, bookmarksButton);
            require(bookmarkPanel.isVisible && highlighted(bookmarksButton));

            fixtureCursor = NSMakePoint(-10000, -10000);
            moveMenuPointer(controller, controller.view, NSMakePoint(0, 5));
            hoverMenuRow(controller, recent);
            hoverMenuRow(controller, bookmarksButton);
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.20]];
            require(bookmarkPanel.isVisible && !recentPanel.isVisible && highlighted(bookmarksButton));
            [controller focusBookmarks:nil];
            NSSearchField *search = [bookmarks valueForKey:@"search"];
            require(search.currentEditor);
            moveMenuPointer(controller, controller.view, NSMakePoint(0, 5));
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.20]];
            require(bookmarkPanel.isVisible && search.currentEditor);
            method_setImplementation(cursorMethod, cursor);
            hoverMenuRow(controller, settingsButton);
            require(!bookmarkPanel.isVisible && highlighted(settingsButton) && !highlighted(bookmarksButton));
            puts("ok");
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "editing-shortcuts")) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            [NSApp finishLaunching];
            IMP originalClipboard = beginFixtureClipboard();
            id editingMonitor = kuriInstallTextEditingMonitor();
            settings = [[[KuriSettings alloc] init] autorelease];
            [settings.window makeKeyAndOrderFront:nil];
            [settings applyResponse:@{@"kubeconfig_fingerprint": @"fingerprint", @"contexts": @[@"prod"],
                @"config": @{@"kubernetes": @{@"config_path": @"/tmp/config"},
                    @"port_forward": @{@"keep_alive_enabled": @YES, @"auto_healing_enabled": @YES}}}];
            [settings selectTab:@"Network"];
            NSDictionary *fields = [settings valueForKey:@"fields"];
            for (NSString *key in @[@"domain", @"port", @"minutes", @"check_seconds", @"min_port", @"max_port"]) {
                checkEditingShortcuts(fields[key], [key isEqual:@"domain"] ? @"kuri.localhost" : @"1234", NO);
            }
            [settings selectTab:@"General"];
            NSStackView *contexts = [settings valueForKey:@"contexts"];
            NSStackView *contextRow = contexts.arrangedSubviews.firstObject;
            [settings openAlias:contextRow.arrangedSubviews[1]];
            checkEditingShortcuts([settings valueForKey:@"aliasField"], @"my-alias", NO);
            [settings closeDialog:nil];

            [settings selectTab:@"Bookmark"];
            KuriBookmarkSettings *bookmarks = [settings valueForKey:@"bookmarks"];
            NSDictionary *item = @{@"id": @"item", @"name": @"API", @"context": @"prod", @"namespace": @"default",
                @"service": @"api", @"kubeconfig_path": @"/tmp/config", @"uri_path": @"old"};
            replyToBookmarkRequest(bookmarkSequence, @"list", @{@"items": @[item]});
            [bookmarks openEditor:nil];
            checkEditingShortcuts([bookmarks valueForKey:@"name"], @"my bookmark", NO);
            checkEditingShortcuts([bookmarks valueForKey:@"uriPath"], @"v1/status", NO);
            replyToBookmarkRequest(bookmarkSequence, @"contexts", @{@"options": @[@"prod", @"dev"],
                @"kubeconfig_path": @"/tmp/config", @"kubeconfig_fingerprint": @"file"});
            NSArray *selects = [bookmarks valueForKey:@"selects"];
            [selects[0] performClick:nil];
            KuriBookmarkChoices *choices = [bookmarks valueForKey:@"choices"];
            checkEditingShortcuts([choices valueForKey:@"search"], @"prod", NO);
            require([[choices valueForKey:@"filtered"] isEqual:@[@"prod"]]);
            [settings closeDialog:nil];

            NSTableView *items = [bookmarks valueForKey:@"table"];
            FixtureBookmarkClick *click = [[[FixtureBookmarkClick alloc] initWithFrame:NSZeroRect] autorelease];
            click.row = 0;
            [NSApp sendAction:items.doubleAction to:items.target from:click];
            checkEditingShortcuts([bookmarks valueForKey:@"name"], @"renamed", NO);
            checkEditingShortcuts([bookmarks valueForKey:@"uriPath"], @"v2/status", NO);
            [settings closeDialog:nil];
            [settings.window orderOut:nil];

            KuriPopover *controller = [[[KuriPopover alloc] init] autorelease];
            NSWindow *menuWindow = [[[NSWindow alloc] initWithContentRect:NSMakeRect(90, 100, 346, 250)
                styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO] autorelease];
            menuWindow.contentView = controller.view;
            [controller setValue:[[[FixtureShownPopover alloc] init] autorelease] forKey:@"popover"];
            [controller applyView:@{@"known": @NO}];
            NSButton *bookmarksButton = [controller valueForKey:@"bookmarkButton"];
            hoverMenuRow(controller, bookmarksButton);
            NSPanel *panel = [controller valueForKey:@"bookmarkPanel"];
            KuriBookmarkMenuView *menu = [controller valueForKey:@"bookmarkMenu"];
            require(panel.isVisible);
            replyToBookmarkRequest(bookmarkSequence, @"menu", @{@"rows": @[
                @{@"id": @"one", @"name": @"Invoices", @"label": @"api.default.prod", @"url": @"http://localhost"},
                @{@"id": @"two", @"name": @"Other", @"label": @"web.default.prod", @"url": @"http://localhost"}
            ]});
            [menu layoutSubtreeIfNeeded];
            NSSearchField *search = [menu valueForKey:@"search"];
            NSPoint point = [search convertPoint:NSMakePoint(NSMidX(search.bounds), NSMidY(search.bounds)) toView:nil];
            NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:point modifierFlags:0
                timestamp:0 windowNumber:panel.windowNumber context:nil eventNumber:2 clickCount:1 pressure:0];
            [NSApp postEvent:up atStart:YES];
            [NSApp sendEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0
                timestamp:0 windowNumber:panel.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1]];
            require(search.currentEditor && panel.firstResponder == search.currentEditor);
            checkEditingShortcuts(search, @"Invoices", YES);
            require([[[menu valueForKey:@"visibleRows"] valueForKey:@"id"] isEqual:@[@"one"]]);
            [controller closeBookmarks];
            [NSEvent removeMonitor:editingMonitor];
            endFixtureClipboard(originalClipboard);
            puts("ok");
            return 0;
        }
        if (argc == 2 && (!strcmp(argv[1], "bookmark-navigation") || !strcmp(argv[1], "bookmark-choice-hover"))) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            [NSApp finishLaunching];
            [NSApp activate];
            settings = [[[KuriSettings alloc] init] autorelease];
            [settings.window makeKeyAndOrderFront:nil];
            [settings selectTab:@"Bookmark"];
            KuriBookmarkSettings *bookmarks = [settings valueForKey:@"bookmarks"];
            replyToBookmarkRequest(bookmarkSequence, @"list", @{@"items": @[]});
            [bookmarks openEditor:nil];
            NSWindow *dialog = [settings valueForKey:@"dialog"];
            NSRunLoop *loop = NSRunLoop.currentRunLoop;
            [loop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
            NSTextField *name = [bookmarks valueForKey:@"name"];
            NSTextField *path = [bookmarks valueForKey:@"uriPath"];
            KuriBookmarkChoices *picker = [bookmarks valueForKey:@"choices"];
            NSPopover *popover = [picker valueForKey:@"popover"];
            NSSearchField *search = [picker valueForKey:@"search"];
            Method keyState = class_getInstanceMethod(NSWindow.class, @selector(isKeyWindow));
            originalIsKeyWindow = (void *)method_setImplementation(keyState, (IMP)fixtureIsKeyWindow);
            fixtureKeyWindow = dialog;
            require(dialog.firstResponder == name.currentEditor);
            [NSApp sendEvent:windowKeyEvent(dialog, @"\t", 48, 0)];
            require(!popover.isShown && dialog.firstResponder == name.currentEditor);
            NSArray *contextOptions = @[@"prod", @"prod-test", @"dev-1", @"dev-2", @"dev-3", @"dev-4",
                @"dev-5", @"dev-6", @"dev-7", @"dev-8", @"dev-9", @"dev-10"];
            replyToBookmarkRequest(bookmarkSequence, @"contexts", @{@"options": contextOptions,
                @"kubeconfig_path": @"/tmp/config", @"kubeconfig_fingerprint": @"file"});
            require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 0);
            NSTableView *table = [picker valueForKey:@"table"];
            if (!strcmp(argv[1], "bookmark-choice-hover")) {
                NSPoint rowPoint = [table convertPoint:NSMakePoint(NSMidX([table rectOfRow:1]), NSMidY([table rectOfRow:1])) toView:nil];
                NSEvent *move = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:rowPoint modifierFlags:0
                    timestamp:0 windowNumber:table.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0];
                [table mouseMoved:move];
                require(table.selectedRow == 1);
                NSTableRowView *row = [table rowViewAtRow:1 makeIfNecessary:YES];
                require(row.isSelected && row.interiorBackgroundStyle == NSBackgroundStyleEmphasized);
                Method locationMethod = class_getInstanceMethod(NSWindow.class, @selector(mouseLocationOutsideOfEventStream));
                IMP originalLocation = method_setImplementation(locationMethod, (IMP)fixtureMouseLocation);
                fixtureCursor = rowPoint;
                NSTextView *editor = (NSTextView *)search.currentEditor;
                require(editor);
                [editor insertText:@"prod" replacementRange:NSMakeRange(0, editor.string.length)];
                require(table.numberOfRows == 2 && table.selectedRow == 1);

                [editor insertText:@"" replacementRange:NSMakeRange(0, editor.string.length)];
                require(table.numberOfRows == (NSInteger)contextOptions.count && table.selectedRow == 1);
                [table scrollRowToVisible:table.numberOfRows - 1];
                NSInteger underPointer = [table rowAtPoint:[table convertPoint:fixtureCursor fromView:nil]];
                require(underPointer > 1 && table.selectedRow == underPointer);
                [table scrollRowToVisible:0];
                method_setImplementation(locationMethod, originalLocation);
                [table mouseExited:nil];
                require(table.selectedRow == -1);

                [editor insertText:@"no matches" replacementRange:NSMakeRange(0, editor.string.length)];
                require(table.numberOfRows == 0 && table.selectedRow == -1);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\r", 36, 0)];
                require(popover.isShown && [bookmarkRequest[@"operation"] isEqual:@"contexts"]);
                [editor insertText:@"" replacementRange:NSMakeRange(0, editor.string.length)];
                require(table.numberOfRows == (NSInteger)contextOptions.count && table.selectedRow == 0);
                FixtureBookmarkClick *click = [[[FixtureBookmarkClick alloc] initWithFrame:NSZeroRect] autorelease];
                click.row = 1;
                [NSApp sendAction:table.action to:table.target from:click];
                require([bookmarkRequest[@"context"] isEqual:@"prod-test"]);
                replyToBookmarkRequest(bookmarkSequence, @"namespaces", @{@"options": @[@"demo"]});
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 1);
            } else {
                [NSApp sendEvent:windowKeyEvent(search.window, @"\r", 36, 0)];
                require(!popover.isShown && [bookmarkRequest[@"context"] isEqual:@"prod"]);
                replyToBookmarkRequest(bookmarkSequence, @"namespaces", @{@"options": @[@"default"]});
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 1);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\x19", 48, NSEventModifierFlagShift)];
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 0);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\t", 48, 0)];
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 1);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\r", 36, 0)];
                uint64_t services = bookmarkSequence;
                require(!popover.isShown && [bookmarkRequest[@"namespace"] isEqual:@"default"]);
                [NSApp sendEvent:windowKeyEvent(dialog, @"\x19", 48, NSEventModifierFlagShift)];
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 0);
                replyToBookmarkRequest(services, @"services", @{@"options": @[@"api"]});
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 0);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\t", 48, 0)];
                [NSApp sendEvent:windowKeyEvent(search.window, @"\t", 48, 0)];
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 2);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\r", 36, 0)];
                replyToBookmarkRequest(bookmarkSequence, @"ports", @{@"options": @[@"web"]});
                require(popover.isShown && [[picker valueForKey:@"field"] integerValue] == 3);
                [NSApp sendEvent:windowKeyEvent(search.window, @"\r", 36, 0)];
                require(!popover.isShown && path.currentEditor && dialog.firstResponder == path.currentEditor);
                [NSApp sendEvent:windowKeyEvent(dialog, @"\t", 48, 0)];
                require(dialog.firstResponder == [bookmarks valueForKey:@"cancel"]);
                [NSApp sendEvent:windowKeyEvent(dialog, @"\t", 48, 0)];
                require(dialog.firstResponder == [bookmarks valueForKey:@"confirm"]);
            }
            fixtureKeyWindow = nil;
            method_setImplementation(keyState, (IMP)originalIsKeyWindow);
            [settings closeDialog:nil];
            [settings.window orderOut:nil];
            puts("ok");
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "bookmark-edit")) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            [settings selectTab:@"Bookmark"];
            KuriBookmarkSettings *bookmarks = [settings valueForKey:@"bookmarks"];
            NSDictionary *saved = @{@"id": @"row", @"name": @"API", @"kubeconfig_path": @"/tmp/config",
                @"context": @"prod", @"namespace": @"default", @"service": @"api", @"port_name": @"http", @"uri_path": @"health"};
            replyToBookmarkRequest(bookmarkSequence, @"list", @{@"items": @[saved]});
            NSTableView *table = [bookmarks valueForKey:@"table"];
            if (table.target != bookmarks || !table.doubleAction) abort();
            FixtureBookmarkClick *click = [[[FixtureBookmarkClick alloc] initWithFrame:NSZeroRect] autorelease];
            click.row = 1;
            [NSApp sendAction:table.doubleAction to:table.target from:click];
            if ([settings valueForKey:@"dialog"]) abort();
            click.row = 0;
            [NSApp sendAction:table.doubleAction to:table.target from:click];
            NSWindow *dialog = [settings valueForKey:@"dialog"];
            NSTextField *name = [bookmarks valueForKey:@"name"], *path = [bookmarks valueForKey:@"uriPath"];
            NSButton *confirm = [bookmarks valueForKey:@"confirm"];
            NSArray *selects = [bookmarks valueForKey:@"selects"];
            if (![dialog.title isEqual:@"Edit Bookmark Item"] || ![confirm.title isEqual:@"Save changes"] ||
                ![name.stringValue isEqual:@"API"] || ![path.stringValue isEqual:@"health"] ||
                ![[selects valueForKey:@"title"] isEqual:@[@"prod", @"default", @"api", @"http"]]) abort();
            replyToBookmarkRequest(bookmarkSequence, @"contexts", @{@"options": @[@"prod"], @"kubeconfig_path": @"/tmp/config",
                @"kubeconfig_fingerprint": @"fingerprint"});
            if (![bookmarkRequest[@"context"] isEqual:@"prod"]) abort();
            replyToBookmarkRequest(bookmarkSequence, @"namespaces", @{@"error": @"Kubernetes is unavailable."});
            if (!confirm.enabled || ![[selects valueForKey:@"title"] isEqual:@[@"prod", @"default", @"api", @"http"]]) abort();
            name.stringValue = @"Draft";
            [settings closeDialog:nil];
            [NSApp sendAction:table.doubleAction to:table.target from:click];
            name = [bookmarks valueForKey:@"name"];
            path = [bookmarks valueForKey:@"uriPath"];
            if (![name.stringValue isEqual:@"API"] || ![path.stringValue isEqual:@"health"]) abort();
            path.stringValue = @"status";
            uint64_t oldOptions = bookmarkSequence;
            [bookmarks saveItem];
            if (![bookmarkRequest[@"original"] isEqual:saved] || ![bookmarkRequest[@"uri_path"] isEqual:@"status"] ||
                ![bookmarkRequest[@"port_name"] isEqual:@"http"] || canceledBookmarkSequence != oldOptions) abort();
            replyToBookmarkRequest(bookmarkSequence, @"update", @{@"items": @[saved], @"error": @"Could not save."});
            if (![settings valueForKey:@"dialog"] || ![path.stringValue isEqual:@"status"]) abort();
            [bookmarks saveItem];
            NSMutableDictionary *updated = [[saved mutableCopy] autorelease];
            updated[@"uri_path"] = @"status";
            replyToBookmarkRequest(bookmarkSequence, @"update", @{@"items": @[updated], @"changed": @YES});
            if ([settings valueForKey:@"dialog"] || ![[bookmarks valueForKey:@"items"] isEqual:@[updated]]) abort();
            [NSApp sendAction:table.doubleAction to:table.target from:click];
            [bookmarks saveItem];
            replyToBookmarkRequest(bookmarkSequence, @"update", @{@"items": @[updated]});
            if ([settings valueForKey:@"dialog"]) abort();
            puts("ok");
            return 0;
        }
        if (argc == 2 && (!strcmp(argv[1], "bookmark-editor") || !strcmp(argv[1], "bookmark-table"))) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            [settings selectTab:@"Bookmark"];
            KuriBookmarkSettings *bookmarks = [settings valueForKey:@"bookmarks"];
            if (!strcmp(argv[1], "bookmark-table")) {
                NSTableView *table = [bookmarks valueForKey:@"table"];
                NSScrollView *scroll = table.enclosingScrollView;
                [bookmarks.view setFrameSize:NSMakeSize(550, 320)];
                [bookmarks.view layoutSubtreeIfNeeded];
                CGFloat height = NSHeight(scroll.contentView.bounds) - scroll.contentView.contentInsets.top;
                if (height != table.rowHeight * 8 || !table.usesAlternatingRowBackgroundColors ||
                    !table.headerView || table.numberOfRows != 0) {
                    fprintf(stderr, "empty table viewport %.1f, expected %.1f, header %s, clip %s, field %s, visible %s, top inset %.1f, rows %ld\n",
                        height, table.rowHeight * 8, NSStringFromRect(table.headerView.superview.frame).UTF8String,
                        NSStringFromRect(scroll.contentView.frame).UTF8String, NSStringFromRect(scroll.frame).UTF8String,
                        NSStringFromRect(table.visibleRect).UTF8String, scroll.contentView.contentInsets.top, (long)table.numberOfRows);
                    return 1;
                }
                if (![[table.tableColumns valueForKey:@"title"] isEqualToArray:@[@"Name", @"Context", @"Namespace", @"Service", @"Port Name", @"Path"]]) abort();
                NSMutableArray *rows = [NSMutableArray array];
                for (int i = 0; i < 9; i++) [rows addObject:@{@"id": [NSString stringWithFormat:@"%d", i], @"name": @"API", @"uri_path": i == 0 ? @"v1/health" : @""}];
                replyToBookmarkRequest(bookmarkSequence, @"list", @{@"items": rows});
                [bookmarks.view layoutSubtreeIfNeeded];
                if (table.numberOfRows != 9 || NSHeight(scroll.contentView.bounds) - scroll.contentView.contentInsets.top != height ||
                    NSHeight(table.bounds) <= height) {
                    fprintf(stderr, "populated viewport %.1f, expected %.1f, document %.1f, rows %ld\n",
                        NSHeight(scroll.contentView.bounds), height, NSHeight(table.bounds), (long)table.numberOfRows);
                    return 1;
                }
                for (NSAppearanceName appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
                    settings.window.appearance = [NSAppearance appearanceNamed:appearance];
                    [settings.window setContentSize:NSMakeSize(490, 410)];
                    [settings.window.contentView layoutSubtreeIfNeeded];
                    NSTextField *name = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
                    NSTextField *path = [table viewAtColumn:5 row:0 makeIfNecessary:YES];
                    NSTextField *emptyPath = [table viewAtColumn:5 row:1 makeIfNecessary:YES];
                    if (!table.usesAlternatingRowBackgroundColors || ![name.stringValue isEqual:@"API"] ||
                        ![path.stringValue isEqual:@"/v1/health"] || emptyPath.stringValue.length ||
                        NSHeight(scroll.contentView.bounds) - scroll.contentView.contentInsets.top != height) abort();
                }
                NSRect header = table.headerView.superview.frame;
                CGFloat start = NSMinY(scroll.contentView.bounds);
                [table scrollRowToVisible:8];
                if (!NSEqualRects(header, table.headerView.superview.frame) || NSMinY(scroll.contentView.bounds) <= start) abort();
                FixtureBookmarkDrag *drag = [[[FixtureBookmarkDrag alloc] init] autorelease];
                drag.draggingSource = table;
                NSDraggingSession *session = (NSDraggingSession *)drag;
                drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
                [drag.draggingPasteboard writeObjects:@[[table.dataSource tableView:table pasteboardWriterForRow:0]]];
                [table.dataSource tableView:table draggingSession:session willBeginAtPoint:NSZeroPoint
                    forRowIndexes:[NSIndexSet indexSetWithIndex:0]];
                if ([table.dataSource tableView:table validateDrop:(id<NSDraggingInfo>)drag proposedRow:9
                    proposedDropOperation:NSTableViewDropAbove] != NSDragOperationMove ||
                    ![table.dataSource tableView:table acceptDrop:(id<NSDraggingInfo>)drag row:9
                    dropOperation:NSTableViewDropAbove]) abort();
                if (![bookmarkRequest[@"before"] isEqual:@[@"0", @"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8"]] ||
                    ![bookmarkRequest[@"order"] isEqual:@[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"0"]]) abort();
                [rows addObject:rows.firstObject];
                [rows removeObjectAtIndex:0];
                replyToBookmarkRequest(bookmarkSequence, @"reorder", @{@"items": rows, @"changed": @YES});
                [table.dataSource tableView:table draggingSession:session endedAtPoint:NSZeroPoint operation:NSDragOperationMove];
                [drag.draggingPasteboard releaseGlobally];
                [table selectRowIndexes:[NSIndexSet indexSetWithIndex:4] byExtendingSelection:NO];
                [bookmarks removeItem:nil];
                if (![bookmarkRequest[@"id"] isEqualToString:@"5"]) abort();
                [rows removeObjectAtIndex:4];
                replyToBookmarkRequest(bookmarkSequence, @"remove", @{@"items": rows, @"changed": @YES});
                if (table.numberOfRows != 8) abort();
                [bookmarks reload];
                replyToBookmarkRequest(bookmarkSequence, @"list", @{@"items": rows});
                if (![[[bookmarks valueForKey:@"items"] valueForKey:@"id"] isEqual:@[@"1", @"2", @"3", @"4", @"6", @"7", @"8", @"0"]]) abort();
            } else {
                replyToBookmarkRequest(bookmarkSequence, @"list", @{@"items": @[]});
                [bookmarks openEditor:nil];
                uint64_t canceled = bookmarkSequence;
                [settings closeDialog:nil];
                if (canceledBookmarkSequence != canceled || canceledBookmarkRequests != 1) abort();
                [bookmarks openEditor:nil];
                uint64_t current = bookmarkSequence;
                replyToBookmarkRequest(canceled, nil, @{@"options": @[@"stale"]});
                NSArray<NSButton *> *selects = [bookmarks valueForKey:@"selects"];
                if (selects[0].enabled || selects[1].enabled || selects[2].enabled || selects[3].enabled) abort();
                replyToBookmarkRequest(current, @"contexts", @{@"options": @[@"prod", @"preview"],
                    @"kubeconfig_path": @"/tmp/config", @"kubeconfig_fingerprint": @"file"});
                if (!selects[0].enabled || selects[1].enabled) abort();
                KuriBookmarkChoices *picker = [bookmarks valueForKey:@"choices"];
                [picker setValue:@[@"alpha", @"production", @"test-PROD"] forKey:@"options"];
                [picker filter:@"PROD"];
                if (![[picker valueForKey:@"filtered"] isEqual:@[@"production", @"test-PROD"]]) abort();

                [bookmarks choose:@"prod" forField:0];
                uint64_t staleNamespace = bookmarkSequence;
                [bookmarks choose:@"preview" forField:0];
                if (canceledBookmarkSequence != staleNamespace || canceledBookmarkRequests != 2) abort();
                replyToBookmarkRequest(staleNamespace, nil, @{@"options": @[@"stale"]});
                if (selects[1].enabled) abort();
                replyToBookmarkRequest(bookmarkSequence, @"namespaces", @{@"options": @[@"default"]});
                [bookmarks choose:@"default" forField:1];
                replyToBookmarkRequest(bookmarkSequence, @"services", @{@"options": @[@"api"]});
                [bookmarks choose:@"api" forField:2];
                replyToBookmarkRequest(bookmarkSequence, @"ports", @{@"options": @[@"web", @"admin"]});
                if (!selects[3].enabled) abort();
                NSTextField *name = [bookmarks valueForKey:@"name"];
                NSWindow *dialog = [settings valueForKey:@"dialog"];
                [dialog.contentView layoutSubtreeIfNeeded];
                for (NSButton *select in selects) {
                    if (NSWidth(select.frame) != NSWidth(name.frame) || NSWidth(select.frame) < 200) abort();
                }
                NSTextField *uriPath = [bookmarks valueForKey:@"uriPath"];
                if (uriPath.stringValue.length || NSWidth(uriPath.frame) != NSWidth(name.frame)) abort();
                name.stringValue = @"Shared name";
                uriPath.stringValue = @" /v1/health/ ";
                [bookmarks saveItem];
                if (![bookmarkRequest[@"name"] isEqual:name.stringValue] || ![bookmarkRequest[@"context"] isEqual:@"preview"] ||
                    ![bookmarkRequest[@"uri_path"] isEqual:uriPath.stringValue]) abort();
                [settings closeDialog:nil];
                if (![settings valueForKey:@"dialog"] || canceledBookmarkRequests != 2) abort();
                replyToBookmarkRequest(bookmarkSequence, @"add", @{@"error": @"Choose a Port Name."});
                NSTextField *status = [bookmarks valueForKey:@"editorStatus"];
                if (![settings valueForKey:@"dialog"] || ![status.stringValue isEqual:@"Choose a Port Name."]) abort();
                [bookmarks choose:@"web" forField:3];
                [bookmarks saveItem];
                if (![bookmarkRequest[@"port_name"] isEqual:@"web"]) abort();
                replyToBookmarkRequest(bookmarkSequence, @"add", @{@"duplicate": @YES});
                if (![settings valueForKey:@"dialog"] || !status.hidden || ![name.stringValue isEqual:@"Shared name"]) abort();
                [bookmarks saveItem];
                replyToBookmarkRequest(bookmarkSequence, @"add", @{@"changed": @YES, @"items": @[@{@"id": @"new"}]});
                if ([settings valueForKey:@"dialog"]) abort();
            }
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "alias-dialog") == 0) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            [settings applyResponse:@{@"kubeconfig_fingerprint": @"fingerprint", @"contexts": @[@"aws-dev"],
                @"config": @{@"kubernetes": @{@"config_path": @"/tmp/kubeconfig",
                    @"context_aliases": @{@"/tmp/kubeconfig": @{@"aws-dev": @"previous"}}}}}];
            NSStackView *contexts = [settings valueForKey:@"contexts"];
            NSStackView *row = contexts.arrangedSubviews.firstObject;
            NSStackView *labels = row.arrangedSubviews.firstObject;
            NSTextField *displayAlias = labels.arrangedSubviews.lastObject;
            if (![displayAlias.stringValue isEqualToString:@"(previous)"] || ![displayAlias.textColor isEqual:NSColor.secondaryLabelColor]) abort();
            NSButton *edit = row.arrangedSubviews[1];
            [settings openAlias:edit];
            NSWindow *dialog = [settings valueForKey:@"dialog"];
            NSTextField *input = [settings valueForKey:@"aliasField"];
            if (![dialog.title isEqualToString:@"aws-dev"] || ![input.stringValue isEqualToString:@"aws-dev"]) abort();
            [settings closeDialog:nil];
            [settings openAlias:edit];
            input = [settings valueForKey:@"aliasField"];
            input.stringValue = @"dev";
            caseName = @"save_alias";
            [settings saveAlias:nil];
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "auto-healing") == 0) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            [settings applyResponse:@{@"config": @{@"port_forward": @{}}}];
            NSButton *switchControl = [settings valueForKey:@"autoHealing"];
            NSTextField *interval = [[settings valueForKey:@"fields"] objectForKey:@"check_seconds"];
            if (switchControl.state != NSControlStateValueOn || !interval.enabled || ![interval.stringValue isEqualToString:@"10"]) abort();
            [settings applyResponse:@{@"config": @{@"port_forward": @{@"auto_healing_enabled": @NO, @"connection_check_interval_seconds": @20}}}];
            if (switchControl.state != NSControlStateValueOff || interval.enabled || ![interval.stringValue isEqualToString:@"20"]) abort();
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "transfer") == 0) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            [settings openTransferDialog:NO keepingSelection:nil];
            if (settings.selectedTransferFields.count != 10) abort();
            [settings deselectAllTransfer:nil];
            if (settings.selectedTransferFields.count != 0 || [[settings valueForKey:@"transferConfirm"] isEnabled]) abort();
            [settings closeDialog:nil];
            [settings setValue:@{@"fields": @[@"context_aliases", @"port"]} forKey:@"transferPreview"];
            [settings openTransferDialog:YES keepingSelection:nil];
            [settings deselectAllTransfer:nil];
            [settings selectAllTransfer:nil];
            if (![[NSSet setWithArray:settings.selectedTransferFields] isEqual:[NSSet setWithArray:@[@"port", @"context_aliases"]]]) abort();
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "transfer-refresh") == 0) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            [settings setValue:@"/tmp/import.yaml" forKey:@"transferPath"];
            [settings setValue:@{@"transfer_operation": @"import", @"fields": @[@"context_aliases"]} forKey:@"pending"];
            caseName = @"refresh";
            [settings applyResponse:@{@"refresh": @YES}];
            NSDictionary *request = [settings valueForKey:@"pending"];
            if (![request[@"fields"] isEqual:@[@"context_aliases"]]) abort();
            [settings applyResponse:@{@"fields": @[@"domain", @"port", @"context_aliases"]}];
            if (![settings.selectedTransferFields isEqual:@[@"context_aliases"]]) abort();
            [settings closeDialog:nil];
            [settings setValue:request forKey:@"pending"];
            [settings applyResponse:@{@"fields": @[@"domain", @"port"]}];
            if (settings.selectedTransferFields.count || [[settings valueForKey:@"transferConfirm"] isEnabled]) abort();
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "transfer-draft") == 0) {
            [NSApplication sharedApplication];
            settings = [[[TransferFixtureSettings alloc] init] autorelease];
            NSDictionary *enabled = @{@"saved": @YES, @"config": @{@"port_forward": @{@"keep_alive_enabled": @YES, @"keep_alive_minutes": @60}}};
            NSDictionary *disabled = @{@"saved": @YES, @"config": @{@"port_forward": @{@"keep_alive_enabled": @NO, @"keep_alive_minutes": @60}}};
            [settings applyResponse:enabled];
            NSTextField *minutes = [[settings valueForKey:@"fields"] objectForKey:@"minutes"];
            minutes.stringValue = @"95";
            [settings setValue:@{@"transfer_operation": @"import", @"fields": @[@"keep_alive_enabled"]} forKey:@"pending"];
            [settings applyResponse:@{@"settings": disabled}];
            if (minutes.enabled || ![minutes.stringValue isEqualToString:@"95"]) abort();
            [settings setValue:@{@"auto_start": @YES} forKey:@"pending"];
            [settings applyResponse:disabled];
            if (![minutes.stringValue isEqualToString:@"95"]) abort();
            [settings setValue:@{@"keep_alive": @YES} forKey:@"pending"];
            [settings applyResponse:enabled];
            if (!minutes.enabled || ![minutes.stringValue isEqualToString:@"95"]) abort();
            [settings setValue:@{@"keep_alive": @NO} forKey:@"pending"];
            [settings applyResponse:disabled];
            if (![minutes.stringValue isEqualToString:@"60"]) abort();
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "tabs") == 0) {
            [NSApplication sharedApplication];
            settings = [[[KuriSettings alloc] init] autorelease];
            NSTabView *tabs = [settings valueForKey:@"tabs"];
            if (tabs.numberOfTabViewItems != 4 || !settings.window.toolbar) abort();
            for (NSAppearanceName appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
                settings.window.appearance = [NSAppearance appearanceNamed:appearance];
                [settings.window setContentSize:NSMakeSize(490, 410)];
                [settings.window.contentView layoutSubtreeIfNeeded];
                if (NSWidth(tabs.frame) < 460 || NSHeight(tabs.frame) < 300) abort();
            }
            NSMutableArray *titles = [NSMutableArray array];
            for (NSTabViewItem *tab in tabs.tabViewItems) {
                if (![tab.view isKindOfClass:NSScrollView.class]) abort();
                [titles addObject:tab.label];
            }
            NSTextField *port = [[settings valueForKey:@"fields"] objectForKey:@"port"];
            [settings selectTab:@"Network"];
            port.stringValue = @"38473";
            [settings selectTab:@"About"];
            [settings selectTab:@"Network"];
            if (![port.stringValue isEqualToString:@"38473"] || ![settings.window.toolbar.selectedItemIdentifier isEqualToString:@"Network"]) abort();
            puts([titles componentsJoinedByString:@" "].UTF8String);
            return 0;
        }
        if (argc == 3 && (!strcmp(argv[1], "log-settings") || !strcmp(argv[1], "log-actions") ||
                          !strcmp(argv[1], "log-close") || !strcmp(argv[1], "log-error-routing"))) {
            [NSApplication sharedApplication];
            settings = [[[KuriSettings alloc] init] autorelease];
            NSString *directory = [NSString stringWithUTF8String:argv[2]];
            NSString *applied = [directory stringByAppendingPathComponent:@"active"];
            NSDictionary *reply = @{
                @"config": @{@"port_forward": @{}, @"server": @{@"port": @80}},
                @"log_settings": @{@"directory": directory, @"max_size_mib": @100, @"max_age_hours": @72},
                @"active_log_directory": applied,
            };
            [settings applyResponse:reply];
            NSTabView *tabs = [settings valueForKey:@"tabs"];
            NSStackView *logRow = (NSStackView *)settingsTabSections(tabs, @"General").arrangedSubviews.lastObject;
            require([[(NSTextField *)logRow.arrangedSubviews.firstObject stringValue] isEqual:@"Logs"]);
            NSStackView *logs = (NSStackView *)logRow.arrangedSubviews.lastObject;
            for (NSStackView *aboutSection in settingsTabSections(tabs, @"About").arrangedSubviews) {
                NSTextField *title = (NSTextField *)aboutSection.arrangedSubviews.firstObject;
                require(![title isKindOfClass:NSTextField.class] || ![title.stringValue isEqual:@"Logs"]);
            }
            NSStackView *actions = (NSStackView *)logs.arrangedSubviews.lastObject;
            NSButton *save = nil;
            for (NSView *view in logs.arrangedSubviews) {
                if ([view isKindOfClass:NSButton.class] && [((NSButton *)view).title isEqual:@"Save Log Settings"]) {
                    save = (NSButton *)view;
                }
            }
            require(save && [logs customSpacingAfterView:save] == 18);
            require([[(NSButton *)actions.arrangedSubviews[0] title] isEqual:@"Show Logs"]);
            require([[(NSButton *)actions.arrangedSubviews[1] title] isEqual:@"Open Log Directory"]);
            NSDictionary *fields = [settings valueForKey:@"fields"];
            NSTextField *path = fields[@"log_directory"], *size = fields[@"log_max_size_mib"], *age = fields[@"log_max_age_hours"];
            require([path.stringValue isEqual:directory] && [size.stringValue isEqual:@"100"] && [age.stringValue isEqual:@"72"]);
            for (NSAppearanceName appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
                settings.window.appearance = [NSAppearance appearanceNamed:appearance];
                [settings.window setContentSize:settings.window.minSize];
                [settings.window.contentView layoutSubtreeIfNeeded];
                require(NSWidth(path.frame) > 160);
            }
            if (!strcmp(argv[1], "log-settings")) {
                NSOpenPanel *panel = NSOpenPanel.openPanel;
                method_setImplementation(class_getInstanceMethod(panel.class, @selector(beginSheetModalForWindow:completionHandler:)), (IMP)completeLogDirectoryPanel);
                method_setImplementation(class_getInstanceMethod(panel.class, @selector(URL)), (IMP)logPanelURL);
                chosenLogDirectory = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"new folder"] isDirectory:YES];
                logModalResponse = NSModalResponseCancel;
                [settings chooseLogDirectory:nil];
                require([path.stringValue isEqual:directory]);
                logModalResponse = NSModalResponseOK;
                [settings chooseLogDirectory:nil];
                require([path.stringValue isEqual:chosenLogDirectory.path]);
                ((NSTextField *)fields[@"port"]).stringValue = @"38473";
                size.stringValue = @"0";
                age.stringValue = @"12";
                caseName = @"log-settings";
                [settings saveLogs:nil];
                NSMutableDictionary *failed = [[reply mutableCopy] autorelease];
                failed[@"error"] = @"Enter a maximum log size from 1 to 512 MiB.";
                failed[@"log_error"] = failed[@"error"];
                [settings applyResponse:failed];
                require([size.stringValue isEqual:@"0"] && [age.stringValue isEqual:@"12"]);
                require([((NSTextField *)fields[@"port"]).stringValue isEqual:@"38473"]);
                require(![[settings valueForKey:@"logError"] isHidden]);
                return 0;
            }
            if (!strcmp(argv[1], "log-close")) {
                method_setImplementation(class_getInstanceMethod(NSAlert.class, @selector(beginSheetModalForWindow:completionHandler:)), (IMP)completeLogCloseAlert);
                age.stringValue = @"18";
                logModalResponse = NSAlertThirdButtonReturn;
                [settings confirmClose:NO];
                require([age.stringValue isEqual:@"18"] && ![[settings valueForKey:@"busy"] boolValue]);
                logModalResponse = NSAlertSecondButtonReturn;
                [settings confirmClose:NO];
                require(![[settings valueForKey:@"busy"] boolValue]);
                [settings applyResponse:reply];
                size.stringValue = @"24";
                ((NSTextField *)fields[@"port"]).stringValue = @"38473";
                logModalResponse = NSAlertFirstButtonReturn;
                caseName = @"log-close";
                [settings confirmClose:NO];
                return 0;
            }
            if (!strcmp(argv[1], "log-error-routing")) {
                NSMutableDictionary *failed = [[reply mutableCopy] autorelease];
                failed[@"error"] = @"Could not use the log directory.";
                failed[@"log_error"] = failed[@"error"];
                NSTextField *port = fields[@"port"], *minimumPort = fields[@"min_port"];
                NSTextField *logError = [settings valueForKey:@"logError"];
                NSTextField *serverError = [settings valueForKey:@"serverError"];
                NSTextField *forwardError = [settings valueForKey:@"forwardError"];
                port.stringValue = @"38473";
                minimumPort.stringValue = @"30001";
                size.stringValue = @"0";

                [settings selectTab:@"About"];
                [settings setValue:@{@"reset": @YES} forKey:@"pending"];
                [settings applyResponse:failed];
                require([tabs.selectedTabViewItem.identifier isEqual:@"General"]);
                require(!logError.hidden && [logError.stringValue isEqual:failed[@"log_error"]]);
                require(port.stringValue.intValue == 38473 && minimumPort.stringValue.intValue == 30001);

                for (NSDictionary *pending in @[@{@"port": @"38473", @"log_max_size_mib": @"0"},
                                                 @{@"min_port": @"30001", @"log_max_size_mib": @"0"}]) {
                    [settings selectTab:@"Network"];
                    [settings setValue:pending forKey:@"pending"];
                    [settings applyResponse:failed];
                    require([tabs.selectedTabViewItem.identifier isEqual:@"General"]);
                    require(!logError.hidden && serverError.hidden && forwardError.hidden);
                    require([size.stringValue isEqual:@"0"] && [port.stringValue isEqual:@"38473"] &&
                            [minimumPort.stringValue isEqual:@"30001"]);
                }
                puts("ok");
                return 0;
            }
            NSFileManager *manager = NSFileManager.defaultManager;
            require([manager createDirectoryAtPath:applied withIntermediateDirectories:YES attributes:nil error:NULL]);
            NSString *file = [applied stringByAppendingPathComponent:@"access.log"];
            require([manager createFileAtPath:file contents:[NSData data] attributes:nil]);
            path.stringValue = [directory stringByAppendingPathComponent:@"draft"];
            NSTask *task = [[[NSTask alloc] init] autorelease];
            method_setImplementation(class_getInstanceMethod(task.class, @selector(launchAndReturnError:)), (IMP)captureLogTask);
            method_setImplementation(class_getInstanceMethod(NSWorkspace.sharedWorkspace.class, @selector(openURL:)), (IMP)captureLogDirectory);
            [settings showLogs:nil];
            [settings openLogDirectory:nil];
            require([[openedLogFile stringByStandardizingPath] isEqual:file.stringByStandardizingPath]);
            require([[openedLogDirectory.path stringByStandardizingPath] isEqual:applied.stringByStandardizingPath]);
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "shortcuts") == 0) {
            [NSApplication sharedApplication];
            if (!kuriCommandKey(keyEvent(@"\u3148", 13, NSEventModifierFlagCommand), 13, @"w")) abort();
            if (!kuriCommandKey(keyEvent(@"", 13, NSEventModifierFlagCommand), 13, @"w")) abort();
            if (!kuriCommandKey(keyEvent(@"\u3142", 12, NSEventModifierFlagCommand), 12, @"q")) abort();
            if (!kuriCommandKey(keyEvent(@"w", 8, NSEventModifierFlagCommand), 13, @"w")) abort();
            if (kuriCommandKey(keyEvent(@"w", 13, NSEventModifierFlagCommand | NSEventModifierFlagShift), 13, @"w")) abort();
            if (kuriCommandKey(keyEvent(@"w", 13, 0), 13, @"w")) abort();
            if (kuriCommandKey(keyEvent(@"z", 13, NSEventModifierFlagCommand), 13, @"w")) abort();
            if (kuriCommandKey(keyEvent(@",", 13, NSEventModifierFlagCommand), 13, @"w")) abort();
            if (kuriCommandKey(keyEvent(@"\u00e9", 13, NSEventModifierFlagCommand), 13, @"w")) abort();
            if (kuriCommandKey(keyEvent(@"\u00f8", 13, NSEventModifierFlagCommand), 13, @"w")) abort();
            ShortcutFixtureWindow *window = [[[ShortcutFixtureWindow alloc] initWithContentRect:NSMakeRect(0, 0, 120, 80)
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO] autorelease];
            for (NSString *characters in @[@"w", @"\u3148", @"\u0446"]) {
                window.closePressed = NO;
                if (![window performKeyEquivalent:keyEvent(characters, 13, NSEventModifierFlagCommand)] || !window.closePressed) abort();
            }
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "menus") == 0) {
            [NSApplication sharedApplication];
            KuriStatus *status = [[[KuriStatus alloc] init] autorelease];
            [status buildRightMenu];
            NSArray<NSMenuItem *> *items = status.rightMenu.itemArray;
            if (items.count < 3 || !items[items.count - 2].isSeparatorItem || ![items.lastObject.title isEqualToString:@"Quit"] ||
                ![items[items.count - 3].title isEqualToString:@"Settings..."]) abort();
            for (NSString *characters in @[@"q", @"\u3142", @"\u0439"]) {
                id target = nil;
                SEL action = NULL;
                if (![status menuHasKeyEquivalent:status.rightMenu forEvent:keyEvent(characters, 12, NSEventModifierFlagCommand)
                    target:&target action:&action] || target != status || action != @selector(quit:)) abort();
            }
            id target = nil;
            SEL action = NULL;
            if ([status menuHasKeyEquivalent:status.rightMenu forEvent:keyEvent(@"a", 12, NSEventModifierFlagCommand)
                target:&target action:&action]) abort();
            KuriPopover *popover = [[[KuriPopover alloc] init] autorelease];
            [popover applyView:@{@"known": @YES, @"mode": @"stopped"}];
            NSView *settingsRow = [popover valueForKey:@"settingsButton"], *quitRow = [popover valueForKey:@"quitButton"];
            NSView *separator = [popover valueForKey:@"quitSeparator"];
            if (NSMaxY(settingsRow.frame) > NSMinY(separator.frame) || NSMaxY(separator.frame) > NSMinY(quitRow.frame)) abort();
            puts("ok");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "style-labels") == 0) {
            renderStyleLabels(settings);
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "login-item") == 0) {
            [NSApplication sharedApplication];
            NSStackView *section = [[[NSStackView alloc] initWithFrame:NSZeroRect] autorelease];
            [settings addLoginItemToSection:section];
            if (section.arrangedSubviews.count != 2) abort();
            NSStackView *row = section.arrangedSubviews[0];
            if (row.orientation != NSUserInterfaceLayoutOrientationHorizontal || row.arrangedSubviews.count != 2) abort();
            NSTextField *label = row.arrangedSubviews[0];
            NSButton *button = row.arrangedSubviews[1];
            NSTextField *description = section.arrangedSubviews[1];
            Method method = class_getClassMethod(SMAppService.class, @selector(openSystemSettingsLoginItems));
            IMP original = method_setImplementation(method, (IMP)captureLoginItemsOpen);
            [button performClick:nil];
            method_setImplementation(method, original);
            if (!openedLoginItems) abort();
            printf("%s\n%s\n%s\n%s\n", label.stringValue.UTF8String, button.title.UTF8String,
                   description.stringValue.UTF8String, sel_getName(button.action));
            return 0;
        }
        NSArray<NSString *> *styles = @[@"explicit_context", @"explicit_port", @"current_context"];
        [settings setValue:@{styles[0]: @YES, styles[1]: @YES, styles[2]: @YES} forKey:@"styles"];
        NSArray<NSString *> *checkboxes = [@[@"auto_start", @"keep_alive"] arrayByAddingObjectsFromArray:styles];
        FixtureControl *control = [[[FixtureControl alloc] init] autorelease];
        for (NSNumber *state in @[@(NSControlStateValueOff), @(NSControlStateValueOn)]) {
            control.state = state.integerValue;
            NSString *stateName = control.state == NSControlStateValueOn ? @"true" : @"false";
            for (NSString *identifier in checkboxes) {
                control.identifier = identifier;
                caseName = [NSString stringWithFormat:@"%@/%@", identifier, stateName];
                [settings toggle:(NSButton *)control];
                [settings setValue:@NO forKey:@"busy"];
            }
            control.identifier = @"dev";
            caseName = [@"context/" stringByAppendingString:stateName];
            [settings changeContext:(NSSwitch *)control];
            [settings setValue:@NO forKey:@"busy"];
        }

        [settings setValue:@{@"domain": text(@"kuri.localhost"), @"port": text(@"80"),
                            @"min_port": text(@"30000"), @"max_port": text(@"39999"), @"minutes": text(@"60")}
                    forKey:@"fields"];
        [settings setValue:@{@"port": @"80"} forKey:@"saved"];
        [settings setValue:control forKey:@"keepAlive"];
        caseName = @"save_server";
        [settings saveServer:nil];
        [settings setValue:@NO forKey:@"busy"];
        control.state = NSControlStateValueOff;
        caseName = @"save_forward_without_keep_alive";
        [settings saveForward:nil];
        [settings setValue:@NO forKey:@"busy"];
        control.state = NSControlStateValueOn;
        caseName = @"save_forward_with_keep_alive";
        [settings saveForward:nil];
    }
}
