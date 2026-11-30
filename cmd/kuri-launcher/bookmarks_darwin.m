//go:build cgo

#import "bookmarks_darwin.h"
#import "settings_darwin.h"

extern void kuriGoBookmarkRequest(char *request, uint64_t sequence);
extern void kuriGoCancelBookmarkRequest(uint64_t sequence);
NSNotificationName const KuriBookmarksDidChange = @"KuriBookmarksDidChange";

// Both callers enqueue on the AppKit thread. Only the CLI runs in the background.
static NSMutableDictionary *bookmarkReplies;
static uint64_t bookmarkSequence;

uint64_t kuriRequestBookmarks(NSDictionary *request, void (^reply)(NSDictionary *response)) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!data) {
        reply(@{@"error": @"Could not prepare the bookmark request."});
        return 0;
    }
    NSString *json = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!bookmarkReplies) bookmarkReplies = [[NSMutableDictionary alloc] init];
    uint64_t sequence = ++bookmarkSequence;
    bookmarkReplies[@(sequence)] = [[reply copy] autorelease];
    kuriGoBookmarkRequest((char *)json.UTF8String, sequence);
    return sequence;
}

static void cancelBookmarkRequest(uint64_t sequence) {
    if (!sequence) return;
    [bookmarkReplies removeObjectForKey:@(sequence)];
    kuriGoCancelBookmarkRequest(sequence);
}

void kuriRenderBookmarks(const char *json, uint64_t sequence) {
    @autoreleasepool {
        NSData *data = [NSData dataWithBytes:json length:strlen(json)];
        id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        NSDictionary *response = [value isKindOfClass:NSDictionary.class] ? value :
            @{@"error": @"Could not read the bookmark response."};
        void (^complete)(void) = ^{
            void (^reply)(NSDictionary *) = [[bookmarkReplies[@(sequence)] copy] autorelease];
            [bookmarkReplies removeObjectForKey:@(sequence)];
            if (reply) reply(response);
        };
        if (NSThread.isMainThread) complete();
        else dispatch_async(dispatch_get_main_queue(), complete);
    }
}

@interface KuriSettings (BookmarkDialogs)
- (NSStackView *)createDialog:(NSString *)title size:(NSSize)size;
- (NSStackView *)dialogActions:(NSString *)title action:(SEL)action in:(NSStackView *)stack;
- (void)showDialog;
- (void)closeDialog:(id)sender;
- (void)submitBookmark:(id)sender;
@end

static NSPasteboardType const bookmarkDragType = @"com.github.crmin.kuri.bookmark";
static const CGFloat bookmarkRowHeight = 22;
static NSArray<NSString *> *bookmarkFields(void) {
    return @[@"context", @"namespace", @"service", @"port_name"];
}

static NSString *bookmarkString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSArray *bookmarkArray(id value) {
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

static NSStackView *bookmarkStack(NSUserInterfaceLayoutOrientation orientation, CGFloat spacing) {
    NSStackView *stack = [NSStackView stackViewWithViews:@[]];
    stack.orientation = orientation;
    stack.alignment = orientation == NSUserInterfaceLayoutOrientationVertical ?
        NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
    stack.spacing = spacing;
    stack.distribution = NSStackViewDistributionFill;
    return stack;
}

static void bookmarkAddFullWidth(NSStackView *stack, NSView *view) {
    [stack addArrangedSubview:view];
    [view.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
}

static NSTextField *bookmarkDetail(NSString *message) {
    NSTextField *detail = [NSTextField wrappingLabelWithString:message];
    detail.textColor = NSColor.secondaryLabelColor;
    [detail setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    return detail;
}

static NSScrollView *bookmarkTableScroll(NSTableView *table) {
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = table;
    table.autoresizingMask = NSViewWidthSizable;
    return scroll;
}

@interface KuriBookmarkSettings ()
- (void)acceptChoice:(NSString *)choice forField:(NSInteger)field;
- (void)focusSelect:(NSInteger)field;
@end

@interface KuriBookmarkChoiceRow : NSTableRowView
@end

@implementation KuriBookmarkChoiceRow
- (void)drawSelectionInRect:(NSRect)dirtyRect {
    [NSColor.selectedContentBackgroundColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1) xRadius:4 yRadius:4] fill];
}
- (NSBackgroundStyle)interiorBackgroundStyle {
    return self.selected ? NSBackgroundStyleEmphasized : [super interiorBackgroundStyle];
}
@end

@interface KuriBookmarkChoiceTable : NSTableView
@property(nonatomic) BOOL followingPointer;
@property(nonatomic, retain) NSTrackingArea *pointerTrackingArea;
- (void)refreshPointerSelection;
@end

@implementation KuriBookmarkChoiceTable
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.pointerTrackingArea) return;
    self.pointerTrackingArea = [[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect
        owner:self userInfo:nil] autorelease];
    [self addTrackingArea:self.pointerTrackingArea];
}
- (void)updatePointerRow:(NSPoint)locationInWindow {
    NSPoint point = [self convertPoint:locationInWindow fromView:nil];
    NSInteger row = NSPointInRect(point, self.visibleRect) ? [self rowAtPoint:point] : -1;
    if (row == self.selectedRow) return;
    if (row < 0) [self deselectAll:nil];
    else [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
}
- (void)refreshPointerSelection {
    if (self.followingPointer) [self updatePointerRow:self.window.mouseLocationOutsideOfEventStream];
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseMoved:(NSEvent *)event {
    self.followingPointer = YES;
    [self updatePointerRow:event.locationInWindow];
}
- (void)mouseExited:(NSEvent *)event {
    if (self.followingPointer) [self deselectAll:nil];
    self.followingPointer = NO;
}
- (void)dealloc {
    [_pointerTrackingArea release];
    [super dealloc];
}
@end

@interface KuriBookmarkChoices : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSPopoverDelegate>
@property(nonatomic, assign) KuriBookmarkSettings *owner;
@property(nonatomic, retain) NSPopover *popover;
@property(nonatomic, retain) NSSearchField *search;
@property(nonatomic, retain) KuriBookmarkChoiceTable *table;
@property(nonatomic, copy) NSArray<NSString *> *options;
@property(nonatomic, copy) NSArray<NSString *> *filtered;
@property(nonatomic) NSInteger field;
- (void)showBelow:(NSButton *)button options:(NSArray<NSString *> *)options;
- (void)close;
@end

@implementation KuriBookmarkChoices
- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    self.popover = [[[NSPopover alloc] init] autorelease];
    self.popover.behavior = NSPopoverBehaviorTransient;
    self.popover.animates = NO;
    self.popover.delegate = self;
    NSViewController *content = [[[NSViewController alloc] init] autorelease];
    NSStackView *body = bookmarkStack(NSUserInterfaceLayoutOrientationVertical, 6);
    body.edgeInsets = NSEdgeInsetsMake(8, 8, 8, 8);
    self.search = [[[NSSearchField alloc] initWithFrame:NSZeroRect] autorelease];
    self.search.placeholderString = @"Search...";
    self.search.delegate = self;
    [self.search setAccessibilityLabel:@"Search options"];
    [body addArrangedSubview:self.search];

    self.table = [[[KuriBookmarkChoiceTable alloc] initWithFrame:NSZeroRect] autorelease];
    self.table.headerView = nil;
    self.table.style = NSTableViewStylePlain;
    self.table.rowHeight = bookmarkRowHeight;
    [self.table addTableColumn:[[[NSTableColumn alloc] initWithIdentifier:@"option"] autorelease]];
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.target = self;
    self.table.action = @selector(selectClicked:);
    NSScrollView *scroll = bookmarkTableScroll(self.table);
    scroll.contentView.postsBoundsChangedNotifications = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(optionsDidScroll:)
        name:NSViewBoundsDidChangeNotification object:scroll.contentView];
    [body addArrangedSubview:scroll];
    [scroll.heightAnchor constraintEqualToConstant:bookmarkRowHeight * 7].active = YES;
    [scroll.widthAnchor constraintEqualToConstant:244].active = YES;
    [self.search.widthAnchor constraintEqualToAnchor:scroll.widthAnchor].active = YES;
    content.view = body;
    self.popover.contentViewController = content;
    self.popover.contentSize = NSMakeSize(260, 200);
    return self;
}

- (void)showBelow:(NSButton *)button options:(NSArray<NSString *> *)options {
    [self close];
    self.field = button.tag;
    self.options = options;
    self.table.followingPointer = NO;
    self.search.stringValue = @"";
    [self filter:@""];
    [self.popover showRelativeToRect:button.bounds ofView:button preferredEdge:NSMaxYEdge];
}

- (void)popoverDidShow:(NSNotification *)note {
    self.search.window.acceptsMouseMovedEvents = YES;
    [self.search.window makeFirstResponder:self.search];
}
- (void)close { [self.popover close]; }

- (NSString *)labelForChoice:(NSString *)choice {
    return choice.length ? choice : @"Default port";
}

- (void)filter:(NSString *)query {
    NSMutableArray *visible = [NSMutableArray array];
    for (NSString *option in self.options) {
        if (!query.length || [[self labelForChoice:option] localizedCaseInsensitiveContainsString:query])
            [visible addObject:option];
    }
    self.filtered = visible;
    [self.table reloadData];
    if (!visible.count) {
        [self.table deselectAll:nil];
        return;
    }
    [self.table scrollRowToVisible:0];
    if (self.table.followingPointer) [self.table refreshPointerSelection];
    else [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
}

- (void)optionsDidScroll:(NSNotification *)note {
    [self.table refreshPointerSelection];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.filtered.count; }

- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    return [[[KuriBookmarkChoiceRow alloc] initWithFrame:NSZeroRect] autorelease];
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSTextField *label = [NSTextField labelWithString:[self labelForChoice:self.filtered[row]]];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.toolTip = label.stringValue;
    return label;
}

- (void)controlTextDidChange:(NSNotification *)notification {
    [self filter:self.search.stringValue];
}

- (void)selectRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.filtered.count) return;
    NSString *choice = [[self.filtered[row] retain] autorelease];
    NSInteger field = self.field;
    [self close];
    [self.owner acceptChoice:choice forField:field];
}

- (void)selectClicked:(NSTableView *)sender { [self selectRow:sender.clickedRow]; }

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (textView.hasMarkedText) return NO;
    if (command == @selector(cancelOperation:)) {
        [self close];
        [self.owner focusSelect:self.field];
    } else if (command == @selector(insertNewline:)) {
        [self selectRow:self.table.selectedRow];
    } else if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
        if (self.filtered.count) {
            self.table.followingPointer = NO;
            NSInteger step = command == @selector(moveDown:) ? 1 : -1;
            NSInteger selected = self.table.selectedRow;
            if (selected < 0 && step < 0) selected = self.filtered.count;
            NSInteger row = MAX(0, MIN((NSInteger)self.filtered.count - 1, selected + step));
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
            [self.table scrollRowToVisible:row];
        }
    } else {
        return NO;
    }
    return YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    self.popover.delegate = nil;
    self.table.delegate = nil;
    self.table.dataSource = nil;
    self.search.delegate = nil;
    [_popover release];
    [_options release];
    [_filtered release];
    [_search release];
    [_table release];
    [super dealloc];
}
@end

@interface KuriBookmarkSettings () <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, assign) KuriSettings *settings;
@property(nonatomic, retain) NSView *view;
@property(nonatomic, retain) NSTableView *table;
@property(nonatomic, copy) NSArray<NSDictionary *> *items;
@property(nonatomic, retain) NSButton *add;
@property(nonatomic, retain) NSButton *remove;
@property(nonatomic, retain) NSTextField *status;
@property(nonatomic, copy) NSArray<NSString *> *dragOrder;
@property(nonatomic) BOOL available;
@property(nonatomic) BOOL loaded;
@property(nonatomic) BOOL working;
@property(nonatomic) NSUInteger listRequest;

@property(nonatomic, retain) NSTextField *name;
@property(nonatomic, retain) NSTextField *uriPath;
@property(nonatomic, retain) NSTextField *editorStatus;
@property(nonatomic, retain) NSButton *confirm;
@property(nonatomic, retain) NSButton *cancel;
@property(nonatomic, copy) NSArray<NSButton *> *selects;
@property(nonatomic, retain) KuriBookmarkChoices *choices;
@property(nonatomic, retain) NSMutableDictionary<NSString *, NSString *> *selection;
@property(nonatomic, retain) NSMutableDictionary<NSString *, NSArray *> *options;
@property(nonatomic, copy) NSDictionary *kubeconfig;
@property(nonatomic, copy) NSDictionary *originalItem;
@property(nonatomic) NSUInteger editorRequest;
@property(nonatomic) uint64_t optionRequest;
@property(nonatomic) BOOL loadingOptions;
@property(nonatomic) BOOL loadingSavedOptions;
@property(nonatomic) BOOL saving;
@property(nonatomic) NSInteger loadingField;
@property(nonatomic) NSInteger pendingFocusStep;
@property(nonatomic, retain) NSResponder *pendingResponder;
@property(nonatomic, retain) id editorEventMonitor;
@end

@implementation KuriBookmarkSettings
- (instancetype)initWithSettings:(KuriSettings *)settings {
    self = [super init];
    if (!self) return nil;
    self.settings = settings;
    self.items = @[];

    NSStackView *stack = bookmarkStack(NSUserInterfaceLayoutOrientationVertical, 10);
    NSTextField *title = [NSTextField labelWithString:@"Bookmark"];
    title.font = [NSFont boldSystemFontOfSize:13];
    [stack addArrangedSubview:title];
    bookmarkAddFullWidth(stack, bookmarkDetail(@"Open services from the menu bar, even when no port forward is active."));

    self.table = [[[NSTableView alloc] initWithFrame:NSZeroRect] autorelease];
    self.table.identifier = @"bookmark-list";
    self.table.style = NSTableViewStylePlain;
    self.table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    self.table.allowsColumnReordering = NO;
    self.table.allowsMultipleSelection = NO;
    self.table.usesAlternatingRowBackgroundColors = YES;
    self.table.rowHeight = bookmarkRowHeight;
    self.table.intercellSpacing = NSMakeSize(4, 0);
    [self.table setAccessibilityLabel:@"Bookmarks"];
    NSArray *keys = @[@"name", @"context", @"namespace", @"service", @"port_name", @"uri_path"];
    NSArray *titles = @[@"Name", @"Context", @"Namespace", @"Service", @"Port Name", @"Path"];
    NSArray *widths = @[@105, @100, @90, @105, @80, @90];
    for (NSUInteger index = 0; index < keys.count; index++) {
        NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:keys[index]] autorelease];
        column.title = titles[index];
        column.width = [widths[index] doubleValue];
        column.minWidth = 69;
        column.resizingMask = NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask;
        [self.table addTableColumn:column];
    }
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.target = self;
    self.table.doubleAction = @selector(editItem:);
    [self.table registerForDraggedTypes:@[bookmarkDragType]];
    [self.table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];

    NSScrollView *scroll = bookmarkTableScroll(self.table);
    bookmarkAddFullWidth(stack, scroll);
    [scroll.heightAnchor constraintEqualToConstant:bookmarkRowHeight * 8 + NSHeight(self.table.headerView.frame) + 2].active = YES;
    NSStackView *buttons = bookmarkStack(NSUserInterfaceLayoutOrientationHorizontal, 4);
    self.add = [NSButton buttonWithTitle:@"+" target:self action:@selector(openEditor:)];
    self.remove = [NSButton buttonWithTitle:@"-" target:self action:@selector(removeItem:)];
    [self.add setAccessibilityLabel:@"Add bookmark"];
    [self.remove setAccessibilityLabel:@"Remove bookmark"];
    [buttons addArrangedSubview:self.add];
    [buttons addArrangedSubview:self.remove];
    [stack addArrangedSubview:buttons];
    self.status = bookmarkDetail(@"");
    self.status.hidden = YES;
    bookmarkAddFullWidth(stack, self.status);
    self.view = stack;
    [self refreshControls];
    return self;
}

- (void)setAvailable:(BOOL)available {
    _available = available;
    [self refreshControls];
}

- (void)refreshControls {
    BOOL editable = self.available && self.loaded && !self.working;
    self.add.enabled = editable;
    self.remove.enabled = editable && self.table.selectedRow >= 0;
}

- (void)showStatus:(NSString *)message {
    self.status.stringValue = message ?: @"";
    self.status.hidden = !message.length;
}

- (void)reload {
    if (self.working || self.dragOrder || self.selects) return;
    NSUInteger request = ++self.listRequest;
    kuriRequestBookmarks(@{@"operation": @"list"}, ^(NSDictionary *response) {
        if (request != self.listRequest) return;
        NSString *error = response[@"error"];
        self.loaded = !error.length;
        if (self.loaded) [self showItems:bookmarkArray(response[@"items"])];
        [self showStatus:error];
        [self refreshControls];
    });
}

- (void)showItems:(NSArray *)items {
    NSInteger selected = self.table.selectedRow;
    NSString *idToSelect = selected >= 0 && selected < (NSInteger)self.items.count ? self.items[selected][@"id"] : nil;
    self.items = items;
    [self.table reloadData];
    NSUInteger index = [self.items indexOfObjectPassingTest:^BOOL(NSDictionary *item, NSUInteger position, BOOL *stop) {
        return [item[@"id"] isEqualToString:idToSelect];
    }];
    if (index != NSNotFound) [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
    else [self.table deselectAll:nil];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView { return self.items.count; }

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSTextField *field = [tableView makeViewWithIdentifier:column.identifier owner:self];
    if (!field) {
        field = [NSTextField labelWithString:@""];
        field.identifier = column.identifier;
        field.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    field.stringValue = bookmarkString(self.items[row][column.identifier]);
    if ([column.identifier isEqualToString:@"uri_path"] && field.stringValue.length)
        field.stringValue = [@"/" stringByAppendingString:field.stringValue];
    field.toolTip = field.stringValue;
    return field;
}

- (void)tableViewSelectionDidChange:(NSNotification *)note { [self refreshControls]; }

- (id<NSPasteboardWriting>)tableView:(NSTableView *)tableView pasteboardWriterForRow:(NSInteger)row {
    if (!self.add.enabled || row < 0 || row >= (NSInteger)self.items.count) return nil;
    NSPasteboardItem *item = [[[NSPasteboardItem alloc] init] autorelease];
    [item setString:self.items[row][@"id"] forType:bookmarkDragType];
    return item;
}

- (void)tableView:(NSTableView *)tableView draggingSession:(NSDraggingSession *)session
    willBeginAtPoint:(NSPoint)screenPoint forRowIndexes:(NSIndexSet *)rowIndexes {
    self.dragOrder = [self.items valueForKey:@"id"];
    ++self.listRequest;
}

- (NSDragOperation)tableView:(NSTableView *)tableView validateDrop:(id<NSDraggingInfo>)info
    proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
    if ([info draggingSource] != tableView || !self.dragOrder || self.working) return NSDragOperationNone;
    [tableView setDropRow:row dropOperation:NSTableViewDropAbove];
    return NSDragOperationMove;
}

- (BOOL)tableView:(NSTableView *)tableView acceptDrop:(id<NSDraggingInfo>)info
    row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
    if ([info draggingSource] != tableView || operation != NSTableViewDropAbove ||
        row < 0 || row > (NSInteger)self.dragOrder.count || self.working) return NO;
    NSString *item = [[info draggingPasteboard] stringForType:bookmarkDragType];
    if (!item) return NO;
    NSUInteger from = [self.dragOrder indexOfObject:item];
    if (from == NSNotFound) return NO;
    NSUInteger to = row > (NSInteger)from ? (NSUInteger)row - 1 : (NSUInteger)row;
    if (from == to) return NO;
    NSMutableArray *order = [[self.dragOrder mutableCopy] autorelease];
    [order removeObjectAtIndex:from];
    [order insertObject:item atIndex:to];
    [self mutate:@{@"operation": @"reorder", @"before": self.dragOrder, @"order": order}];
    return YES;
}

- (void)tableView:(NSTableView *)tableView draggingSession:(NSDraggingSession *)session
    endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    self.dragOrder = nil;
}

- (void)removeItem:(NSButton *)sender {
    NSInteger row = self.table.selectedRow;
    if (!self.remove.enabled || row < 0 || row >= (NSInteger)self.items.count) return;
    [self mutate:@{@"operation": @"remove", @"id": self.items[row][@"id"]}];
}

- (void)mutate:(NSDictionary *)request {
    self.working = YES;
    ++self.listRequest;
    [self refreshControls];
    kuriRequestBookmarks(request, ^(NSDictionary *response) {
        self.working = NO;
        if ([response[@"items"] isKindOfClass:NSArray.class]) [self showItems:response[@"items"]];
        [self showStatus:response[@"error"]];
        [self refreshControls];
        [self notifyChange:response];
    });
}

- (void)notifyChange:(NSDictionary *)response {
    if ([response[@"changed"] boolValue]) {
        [[NSNotificationCenter defaultCenter] postNotificationName:KuriBookmarksDidChange object:nil];
    }
}

- (void)openEditor:(NSButton *)sender {
    [self openEditorForItem:nil];
}

- (void)editItem:(NSTableView *)sender {
    NSInteger row = sender.clickedRow;
    if (row >= 0 && row < (NSInteger)self.items.count) [self openEditorForItem:self.items[row]];
}

- (void)openEditorForItem:(NSDictionary *)item {
    if (!self.add.enabled || self.selects) return;
    self.originalItem = item;
    NSStackView *body = [self.settings createDialog:(item ? @"Edit Bookmark Item" : @"Add Bookmark Item")
        size:NSMakeSize(480, 320)];
    self.name = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    self.name.identifier = @"bookmark-name";
    self.name.stringValue = bookmarkString(item[@"name"]);
    [self.name setAccessibilityLabel:@"Name"];
    [self addEditorRow:@"Name" optional:YES control:self.name to:body];
    NSMutableArray *selects = [NSMutableArray array];
    NSArray *titles = @[@"Context", @"Namespace", @"Service", @"Port Name"];
    for (NSInteger index = 0; index < (NSInteger)titles.count; index++) {
        NSButton *select = [NSButton buttonWithTitle:@"Choose..." target:self action:@selector(openChoices:)];
        select.alignment = NSTextAlignmentLeft;
        select.image = [NSImage imageWithSystemSymbolName:@"chevron.up.chevron.down" accessibilityDescription:nil];
        select.imagePosition = NSImageTrailing;
        select.bezelStyle = NSBezelStyleRounded;
        select.lineBreakMode = NSLineBreakByTruncatingTail;
        select.tag = index;
        select.identifier = bookmarkFields()[index];
        [select setAccessibilityLabel:titles[index]];
        [self addEditorRow:titles[index] optional:index == 3 control:select to:body];
        [selects addObject:select];
    }
    self.selects = selects;
    self.uriPath = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    self.uriPath.identifier = @"bookmark-uri-path";
    self.uriPath.stringValue = bookmarkString(item[@"uri_path"]);
    [self.uriPath setAccessibilityLabel:@"URI Path"];
    [self addEditorRow:@"URI Path" optional:YES control:self.uriPath to:body];
    self.editorStatus = bookmarkDetail(@"");
    self.editorStatus.hidden = YES;
    bookmarkAddFullWidth(body, self.editorStatus);
    NSStackView *actions = [self.settings dialogActions:(item ? @"Save changes" : @"Add item")
        action:@selector(submitBookmark:) in:body];
    self.cancel = (NSButton *)actions.arrangedSubviews[1];
    self.confirm = (NSButton *)actions.arrangedSubviews.lastObject;
    self.selection = [NSMutableDictionary dictionary];
    [self restoreSavedSelection];
    self.options = [NSMutableDictionary dictionary];
    self.choices = [[[KuriBookmarkChoices alloc] init] autorelease];
    self.choices.owner = self;
    __block KuriBookmarkSettings *editor = self;
    self.editorEventMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown |
        NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown
        handler:^NSEvent *(NSEvent *event) { return [editor handleEditorEvent:event]; }];
    [self.settings showDialog];
    [body.window makeFirstResponder:self.name];
    [self loadField:0];
}

- (void)restoreSavedSelection {
    [self.selection removeAllObjects];
    self.loadingSavedOptions = self.originalItem != nil;
    if (!self.originalItem) return;
    for (NSString *field in bookmarkFields()) self.selection[field] = bookmarkString(self.originalItem[field]);
}

- (BOOL)keepsSavedTarget {
    if (!self.originalItem) return NO;
    for (NSString *field in bookmarkFields()) {
        if (![bookmarkString(self.selection[field]) isEqualToString:bookmarkString(self.originalItem[field])]) return NO;
    }
    return YES;
}

- (void)addEditorRow:(NSString *)title optional:(BOOL)optional control:(NSControl *)control to:(NSStackView *)body {
    NSStackView *row = bookmarkStack(NSUserInterfaceLayoutOrientationHorizontal, 12);
    NSTextField *label = [NSTextField labelWithString:title];
    if (optional) {
        NSMutableAttributedString *text = [[[NSMutableAttributedString alloc] initWithString:title] autorelease];
        [text appendAttributedString:[[[NSAttributedString alloc] initWithString:@" (optional)"
            attributes:@{NSForegroundColorAttributeName: NSColor.secondaryLabelColor}] autorelease]];
        label.attributedStringValue = text;
    }
    [row addArrangedSubview:label];
    [label.widthAnchor constraintEqualToConstant:142].active = YES;
    [row addArrangedSubview:control];
    [control setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    bookmarkAddFullWidth(body, row);
}

- (void)openChoices:(NSButton *)button {
    if (!button.enabled) return;
    [self.choices showBelow:button options:self.options[bookmarkFields()[button.tag]]];
}

- (void)focusSelect:(NSInteger)field {
    NSWindow *window = self.name.window;
    if (!window.isKeyWindow) [window makeKeyWindow];
    [window makeFirstResponder:self.selects[field]];
}

- (NSArray<NSControl *> *)editorControls {
    NSMutableArray<NSControl *> *controls = [NSMutableArray arrayWithObject:self.name];
    [controls addObjectsFromArray:self.selects];
    [controls addObjectsFromArray:@[self.uriPath, self.cancel, self.confirm]];
    return controls;
}

- (void)cancelPendingFocus {
    self.pendingFocusStep = 0;
    self.pendingResponder = nil;
}

- (void)moveFocusFrom:(NSInteger)index step:(NSInteger)step {
    NSWindow *window = self.name.window;
    NSArray<NSControl *> *controls = [self editorControls];
    NSInteger count = controls.count;
    for (NSInteger offset = 1; offset <= count; offset++) {
        NSInteger next = (index + offset * step + count) % count;
        NSControl *control = controls[next];
        if (self.loadingOptions && next == self.loadingField + 1) {
            self.pendingFocusStep = step;
            self.pendingResponder = window.firstResponder;
            return;
        }
        if (!control.enabled) continue;
        [window makeFirstResponder:control];
        if (next > 0 && next <= (NSInteger)self.selects.count) [self openChoices:(NSButton *)control];
        return;
    }
}

- (NSEvent *)handleEditorEvent:(NSEvent *)event {
    NSWindow *window = self.name.window;
    BOOL fromChoices = self.choices.popover.isShown && event.window == self.choices.search.window;
    if (!fromChoices && event.window != window) return event;
    [self cancelPendingFocus];
    NSEventModifierFlags modifiers = event.modifierFlags & (NSEventModifierFlagShift |
        NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl);
    if (event.type != NSEventTypeKeyDown || event.keyCode != 48 ||
        (modifiers && modifiers != NSEventModifierFlagShift) || self.saving) return event;
    NSResponder *responder = event.window.firstResponder;
    if ([responder isKindOfClass:NSTextView.class] && [(NSTextView *)responder hasMarkedText]) return event;
    NSInteger step = modifiers == NSEventModifierFlagShift ? -1 : 1;
    NSArray<NSControl *> *controls = [self editorControls];
    if (fromChoices) {
        NSInteger field = self.choices.field;
        [self.choices close];
        [self focusSelect:field];
        [self moveFocusFrom:field + 1 step:step];
        return nil;
    }
    NSUInteger index = [controls indexOfObjectPassingTest:^BOOL(NSControl *control, NSUInteger position, BOOL *stop) {
        return responder == control || responder == control.currentEditor;
    }];
    [self moveFocusFrom:index == NSNotFound ? (step > 0 ? -1 : 0) : (NSInteger)index step:step];
    return nil;
}

- (void)acceptChoice:(NSString *)choice forField:(NSInteger)field {
    if (!self.selects || self.saving) return;
    [self focusSelect:field];
    [self choose:choice forField:field];
    [self moveFocusFrom:field + 1 step:1];
}

- (void)choose:(NSString *)choice forField:(NSInteger)field {
    if (!self.selects || self.saving) return;
    NSArray *keys = bookmarkFields();
    BOOL nextIsSelect = field + 1 < (NSInteger)keys.count;
    BOOL switchingCatalog = field == 0 && self.loadingSavedOptions == NO && self.originalItem &&
        ![self.kubeconfig[@"kubeconfig_path"] isEqual:self.originalItem[@"kubeconfig_path"]] && !self.options[keys[1]];
    if ([self.selection[keys[field]] isEqualToString:choice] && !switchingCatalog) {
        if (nextIsSelect && ![self.options[keys[field + 1]] count] && !self.loadingOptions) {
            self.loadingSavedOptions = [self keepsSavedTarget];
            [self loadField:field + 1];
        }
        return;
    }
    self.loadingSavedOptions = NO;
    self.selection[keys[field]] = choice;
    for (NSInteger child = field + 1; child < (NSInteger)keys.count; child++) {
        [self.selection removeObjectForKey:keys[child]];
        [self.options removeObjectForKey:keys[child]];
    }
    [self showEditorStatus:nil error:NO];
    if (nextIsSelect) [self loadField:field + 1];
    else [self refreshEditor];
}

- (void)loadField:(NSInteger)field {
    NSArray *operations = @[@"contexts", @"namespaces", @"services", @"ports"];
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithDictionary:self.kubeconfig ?: @{}];
    [request addEntriesFromDictionary:self.selection];
    request[@"operation"] = operations[field];
    NSUInteger generation = ++self.editorRequest;
    cancelBookmarkRequest(self.optionRequest);
    [self cancelPendingFocus];
    self.loadingOptions = YES;
    self.loadingField = field;
    if (!self.editorStatus.stringValue.length) [self showEditorStatus:@"Loading options..." error:NO];
    [self refreshEditor];
    self.optionRequest = kuriRequestBookmarks(request, ^(NSDictionary *response) {
        if (generation != self.editorRequest || !self.selects) return;
        NSWindow *window = self.name.window;
        NSInteger step = window.isKeyWindow && self.pendingResponder == window.firstResponder ? self.pendingFocusStep : 0;
        [self cancelPendingFocus];
        self.optionRequest = 0;
        self.loadingOptions = NO;
        if ([response[@"refresh"] boolValue]) {
            [self reloadEditor:response[@"error"]];
            return;
        }
        NSString *key = bookmarkFields()[field];
        NSArray *options = bookmarkArray(response[@"options"]);
        if (field == 3 && !response[@"error"]) options = [@[@""] arrayByAddingObjectsFromArray:options];
        self.options[key] = options;
        if (field == 0 && !response[@"error"]) {
            self.kubeconfig = @{@"kubeconfig_path": bookmarkString(response[@"kubeconfig_path"]),
                @"kubeconfig_fingerprint": bookmarkString(response[@"kubeconfig_fingerprint"])};
        }
        NSString *notice = response[@"error"];
        BOOL savedCatalog = [self.kubeconfig[@"kubeconfig_path"] isEqual:self.originalItem[@"kubeconfig_path"]];
        NSString *selected = self.selection[key];
        if (!notice.length && self.loadingSavedOptions && field == 0 && !savedCatalog)
            notice = @"Choose a context to use the current kubeconfig.";
        if (!notice.length && self.loadingSavedOptions && savedCatalog && selected &&
            [options containsObject:selected] && field + 1 < (NSInteger)bookmarkFields().count) {
            [self loadField:field + 1];
            if (step) [self moveFocusFrom:field + 1 - step step:step];
            return;
        }
        if (!notice.length && self.loadingSavedOptions && selected.length && ![options containsObject:selected])
            notice = @"A saved selection is unavailable. Choose another option to change it.";
        self.loadingSavedOptions = NO;
        if (!notice.length && !options.count) notice = @"No options available.";
        if (!notice.length && field == 0 && [self.editorStatus.textColor isEqual:NSColor.systemRedColor])
            notice = self.editorStatus.stringValue;
        [self showEditorStatus:notice error:response[@"error"] != nil];
        [self refreshEditor];
        if (step) [self moveFocusFrom:field + 1 - step step:step];
    });
}

- (void)reloadEditor:(NSString *)message {
    [self.choices close];
    [self restoreSavedSelection];
    [self.options removeAllObjects];
    self.kubeconfig = nil;
    [self showEditorStatus:message error:YES];
    [self loadField:0];
}

- (void)showEditorStatus:(NSString *)message error:(BOOL)error {
    self.editorStatus.stringValue = message ?: @"";
    self.editorStatus.textColor = error ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    self.editorStatus.hidden = !message.length;
}

- (void)refreshEditor {
    NSArray *fields = bookmarkFields();
    for (NSUInteger index = 0; index < self.selects.count; index++) {
        NSString *key = fields[index], *value = self.selection[key];
        NSButton *select = self.selects[index];
        BOOL parentReady = index == 0 || [self.selection[fields[index - 1]] length] > 0;
        select.title = value.length ? value : (index == 3 ? @"Default port" : @"Choose...");
        select.toolTip = value;
        select.enabled = !self.saving && parentReady && [self.options[key] count] > 0;
    }
    self.name.enabled = !self.saving;
    self.uriPath.enabled = !self.saving;
    self.cancel.enabled = !self.saving;
    self.confirm.enabled = !self.saving && (!self.loadingOptions || [self keepsSavedTarget]) &&
        [self.selection[@"context"] length] && [self.selection[@"namespace"] length] && [self.selection[@"service"] length];
}

- (void)saveItem {
    if (!self.confirm.enabled || self.saving) return;
    [self.choices close];
    [self cancelPendingFocus];
    BOOL editing = self.originalItem != nil;
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithDictionary:self.kubeconfig ?: @{}];
    [request addEntriesFromDictionary:self.selection];
    request[@"operation"] = editing ? @"update" : @"add";
    if (editing) request[@"original"] = self.originalItem;
    NSTextView *nameEditor = (NSTextView *)self.name.currentEditor;
    NSTextView *pathEditor = (NSTextView *)self.uriPath.currentEditor;
    request[@"name"] = nameEditor ? nameEditor.string : self.name.stringValue;
    request[@"uri_path"] = pathEditor ? pathEditor.string : self.uriPath.stringValue;
    ++self.editorRequest;
    cancelBookmarkRequest(self.optionRequest);
    self.optionRequest = 0;
    self.loadingOptions = NO;
    self.loadingSavedOptions = NO;
    self.saving = YES;
    ++self.listRequest;
    [self refreshEditor];
    kuriRequestBookmarks(request, ^(NSDictionary *response) {
        self.saving = NO;
        [self refreshEditor];
        if ([response[@"duplicate"] boolValue]) return;
        BOOL hasItems = [response[@"items"] isKindOfClass:NSArray.class];
        if (hasItems) [self showItems:response[@"items"]];
        if (hasItems && ![response[@"error"] length]) {
            if (!editing && self.items.count) [self.table scrollRowToVisible:self.items.count - 1];
            [self showStatus:nil];
            [self.settings closeDialog:nil];
            [self notifyChange:response];
        } else if ([response[@"refresh"] boolValue]) {
            [self reloadEditor:response[@"error"]];
        } else {
            [self showEditorStatus:response[@"error"] ?: (editing ? @"Could not save the bookmark." :
                @"Could not add the bookmark.") error:YES];
        }
    });
}

- (void)endEditing {
    if (self.editorEventMonitor) {
        [NSEvent removeMonitor:self.editorEventMonitor];
        self.editorEventMonitor = nil;
    }
    [self cancelPendingFocus];
    ++self.editorRequest;
    cancelBookmarkRequest(self.optionRequest);
    self.optionRequest = 0;
    self.loadingOptions = NO;
    self.loadingSavedOptions = NO;
    [self.choices close];
    self.choices = nil;
    self.name = nil;
    self.uriPath = nil;
    self.selects = nil;
    self.confirm = nil;
    self.cancel = nil;
    self.editorStatus = nil;
    self.selection = nil;
    self.options = nil;
    self.kubeconfig = nil;
    self.originalItem = nil;
}

- (void)dealloc {
    [self endEditing];
    self.table.delegate = nil;
    self.table.dataSource = nil;
    [_view release];
    [_table release];
    [_items release];
    [_add release];
    [_remove release];
    [_status release];
    [_dragOrder release];
    [super dealloc];
}
@end
