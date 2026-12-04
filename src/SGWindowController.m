//
//  SGWindowController.m
//  Scriptographer for Glyphs
//

#import "SGWindowController.h"
#import "SGConsoleController.h"
#import "SGRuntime.h"
#import "SGScript.h"
#import "SGScriptFolders.h"
#import <GlyphsCore/GlyphsCore.h>
#import <GlyphsApp/GlyphsApp.h>

// How deep the tree lists folders:
static const NSUInteger maxDepth = 8;

// The tree, which gives Return and ⌘E to its controller, as Scriptographer's
// did.
@interface SGOutlineView : NSOutlineView
@end

@implementation SGOutlineView

- (void)keyDown:(NSEvent *)event {
	NSString *key = event.charactersIgnoringModifiers;
	BOOL isCommand = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
	if (!isCommand && ([key isEqualToString:@"\r"]
			|| [key isEqualToString:@"\x03"])) {
		[NSApp sendAction:@selector(runScript:) to:self.target from:self];
	} else if (isCommand && [key isEqualToString:@"e"]) {
		[NSApp sendAction:@selector(editScript:) to:self.target from:self];
	} else {
		[super keyDown:event];
	}
}

@end

// A row of the tree: running scripts have their name in the accent colour,
// the tool the Script tool stands for its pencil, but not when selected, on
// the accent colour.
@interface SGScriptCellView : NSTableCellView
@property (nonatomic) BOOL isRunning;
@property (nonatomic) BOOL isActiveTool;
- (void)updateColors;
@end

@implementation SGScriptCellView

- (void)setBackgroundStyle:(NSBackgroundStyle)style {
	[super setBackgroundStyle:style];
	[self updateColors];
}

- (void)updateColors {
	BOOL isSelected = self.backgroundStyle == NSBackgroundStyleEmphasized;
	NSColor *accent = isSelected ? nil : NSColor.controlAccentColor;
	self.imageView.contentTintColor = self.isActiveTool ? accent : nil;
	self.textField.textColor = self.isRunning && accent ? accent
			: NSColor.labelColor;
}

@end

@interface SGWindowController () <NSOutlineViewDataSource,
		NSOutlineViewDelegate, NSWindowDelegate>
@end

@implementation SGWindowController {
	NSArray<SGFolder *> *_folders;
	// The tree's items: the folders, and the URLs of their folders and
	// scripts, the same objects across reloads, so the tree keeps what's open:
	NSMutableDictionary<NSString *, NSURL *> *_items;
	NSMapTable<id, NSArray *> *_children;
	SGOutlineView *_outlineView;
	NSButton *_runButton, *_editButton, *_revealButton;
}

+ (void)addMenuItem {
	NSMenu *menu = [NSApp windowsMenu];
	if (menu) {
		NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Scriptographer"
				action:@selector(showScriptographer:) keyEquivalent:@""];
		item.target = self;
		[menu addItem:[NSMenuItem separatorItem]];
		[menu addItem:item];
		[SGConsoleController addMenuItem];
	}
}

+ (void)runInitScripts {
	SGWindowController *controller = [self sharedController];
	[[SGRuntime sharedRuntime] runInitScriptsIn:
			[controller->_folders valueForKey:@"url"]];
}

+ (void)showScriptographer:(id)sender {
	[[self sharedController] show];
}

+ (instancetype)sharedController {
	static SGWindowController *controller;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		controller = [[SGWindowController alloc] init];
	});
	return controller;
}

- (instancetype)init {
	self = [super initWithTitle:@"Scriptographer" size:NSMakeSize(320, 560)];
	if (self) {
		self.window.delegate = self;
		_items = [NSMutableDictionary dictionary];
		_children = [NSMapTable strongToStrongObjectsMapTable];
		[self setupViews];
		[self reloadScripts];
		SGRuntime *runtime = [SGRuntime sharedRuntime];
		__weak SGWindowController *weakSelf = self;
		runtime.stateHandler = ^{
			[weakSelf reloadData];
		};
		// The folders are listed again when Glyphs comes to the front:
		[NSNotificationCenter.defaultCenter addObserver:self
				selector:@selector(reloadScripts)
				name:NSApplicationDidBecomeActiveNotification object:nil];
	}
	return self;
}

#pragma mark - Folders

// The folders that show, in their order:
- (NSArray<SGFolder *> *)loadFolders {
	return [[SGScriptFolders load] filteredArrayUsingPredicate:
			[NSPredicate predicateWithFormat:@"isVisible == YES"]];
}

- (NSURL *)itemForURL:(NSURL *)url {
	NSURL *item = _items[url.path];
	if (!item) {
		item = url;
		_items[url.path] = item;
	}
	return item;
}

// The folders and scripts in a folder, folders first, by name:
- (NSArray<NSURL *> *)listFolder:(NSURL *)folder depth:(NSUInteger)depth {
	NSMutableArray *folders = [NSMutableArray array];
	NSMutableArray *scripts = [NSMutableArray array];
	for (NSURL *url in [NSFileManager.defaultManager
			contentsOfDirectoryAtURL:folder
			includingPropertiesForKeys:@[NSURLIsDirectoryKey]
			options:NSDirectoryEnumerationSkipsHiddenFiles error:nil]) {
		NSNumber *isDirectory = nil;
		[url getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
		if (isDirectory.boolValue) {
			if (depth < maxDepth) {
				NSURL *item = [self itemForURL:url];
				[_children setObject:[self listFolder:url depth:depth + 1]
						forKey:item];
				[folders addObject:item];
			}
		} else if ([@[@"js", @"pjs"] containsObject:
				url.pathExtension.lowercaseString]) {
			[scripts addObject:[self itemForURL:url]];
		}
	}
	NSComparator byName = ^NSComparisonResult(NSURL *a, NSURL *b) {
		return [a.lastPathComponent localizedStandardCompare:
				b.lastPathComponent];
	};
	[folders sortUsingComparator:byName];
	[scripts sortUsingComparator:byName];
	return [folders arrayByAddingObjectsFromArray:scripts];
}

- (void)reloadScripts {
	id selected = [self selectedItem];
	NSString *selectedPath = [selected isKindOfClass:[SGFolder class]]
			? [selected url].path : [selected path];
	_folders = [self loadFolders];
	[_children removeAllObjects];
	for (SGFolder *folder in _folders)
		[_children setObject:[self listFolder:folder.url depth:0] forKey:folder];
	[_outlineView reloadData];
	if (selectedPath)
		[self selectPath:selectedPath];
	[self updateButtons];
}

// Shows which scripts run, without listing the folders again, or losing the
// selection:
- (void)reloadData {
	id selected = [self selectedItem];
	[_outlineView reloadData];
	NSInteger row = selected ? [_outlineView rowForItem:selected] : -1;
	if (row >= 0) {
		[_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:row]
				byExtendingSelection:NO];
	}
	[self updateButtons];
}

- (void)selectPath:(NSString *)path {
	id item = _items[path];
	for (SGFolder *folder in _folders) {
		if ([folder.url.path isEqualToString:path])
			item = folder;
	}
	if (!item)
		return;
	// Its folders open:
	NSMutableArray *parents = [NSMutableArray array];
	for (NSURL *url = [item isKindOfClass:[NSURL class]]
				? [item URLByDeletingLastPathComponent] : nil;
			url.path.length > 1; url = url.URLByDeletingLastPathComponent) {
		id parent = _items[url.path];
		for (SGFolder *folder in _folders) {
			if ([folder.url.path isEqualToString:url.path])
				parent = folder;
		}
		if (parent)
			[parents insertObject:parent atIndex:0];
	}
	for (id parent in parents)
		[_outlineView expandItem:parent];
	NSInteger row = [_outlineView rowForItem:item];
	if (row >= 0) {
		[_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:row]
				byExtendingSelection:NO];
		[_outlineView scrollRowToVisible:row];
	}
}

- (id)selectedItem {
	NSInteger row = _outlineView.clickedRow >= 0
			? _outlineView.clickedRow : _outlineView.selectedRow;
	return row >= 0 ? [_outlineView itemAtRow:row] : nil;
}

- (NSURL *)selectedScript {
	id item = [self selectedItem];
	return [item isKindOfClass:[NSURL class]]
			&& ![_children objectForKey:item] ? item : nil;
}

- (SGFolder *)folderOf:(id)item {
	if ([item isKindOfClass:[SGFolder class]])
		return item;
	for (SGFolder *folder in _folders) {
		if ([[item path] hasPrefix:[folder.url.path
				stringByAppendingString:@"/"]])
			return folder;
	}
	return nil;
}

// Where new scripts and folders go: the selected folder, or the selected
// script's, unless sealed, then the first folder that isn't, or else My
// Scripts:
- (NSURL *)targetFolder {
	id item = [self selectedItem];
	SGFolder *folder = [self folderOf:item];
	if (!item || folder.isSealed) {
		for (SGFolder *folder in _folders) {
			if (!folder.isSealed)
				return folder.url;
		}
		return [SGScriptFolders myScriptsURL];
	}
	if ([item isKindOfClass:[SGFolder class]])
		return [item url];
	return [_children objectForKey:item] ? item
			: [item URLByDeletingLastPathComponent];
}

// Whether a script is a tool: it defines mouse or key handlers, or uses
// `tool`, as VectorCraft tells them apart:
- (BOOL)isTool:(NSURL *)url {
	NSString *source = [NSString stringWithContentsOfURL:url
			encoding:NSUTF8StringEncoding error:nil];
	if ([source containsString:@"tool."])
		return YES;
	for (NSString *handler in @[@"onMouseDown", @"onMouseUp", @"onMouseDrag",
			@"onMouseMove", @"onKeyDown", @"onKeyUp"]) {
		if ([source containsString:handler])
			return YES;
	}
	return NO;
}

#pragma mark - Actions

- (void)runScript:(id)sender {
	NSURL *url = [self selectedScript];
	SGRuntime *runtime = [SGRuntime sharedRuntime];
	if (url && [runtime runScriptAtURL:url]
			&& [url isEqual:runtime.toolScript.url]) {
		// Tool scripts select the Script tool:
		GSDocument *document = (GSDocument *)
				[[NSDocumentController sharedDocumentController] currentDocument];
		if ([document isKindOfClass:[GSDocument class]]) {
			[document.windowController
					setToolForClass:NSClassFromString(@"SGScriptTool")];
		}
	}
}

// Stops every script and the console, as VectorCraft's Stop does:
- (void)stopScripts:(id)sender {
	[[SGRuntime sharedRuntime] stopAllScripts];
}

- (void)editScript:(id)sender {
	NSURL *url = [self selectedScript];
	if (url)
		[NSWorkspace.sharedWorkspace openURL:url];
}

- (void)revealItem:(id)sender {
	id item = [self selectedItem];
	NSURL *url = [item isKindOfClass:[SGFolder class]] ? [item url] : item;
	if (url)
		[NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
}

// A path in `folder` for `name` that isn't taken, numbered when it is:
- (NSURL *)freeURLIn:(NSURL *)folder name:(NSString *)name
		extension:(NSString *)extension {
	for (NSUInteger i = 1;; i++) {
		NSString *file = i == 1 ? name
				: [NSString stringWithFormat:@"%@ %lu", name, (unsigned long)i];
		NSURL *url = [folder URLByAppendingPathComponent:extension
				? [file stringByAppendingPathExtension:extension] : file];
		if (![NSFileManager.defaultManager fileExistsAtPath:url.path])
			return url;
	}
}

- (void)newScript:(id)sender {
	NSURL *url = [self freeURLIn:[self targetFolder] name:@"New Script"
			extension:@"js"];
	if ([@"// A new script.\n" writeToURL:url atomically:YES
			encoding:NSUTF8StringEncoding error:nil]) {
		[self reloadScripts];
		[self selectPath:url.path];
		[NSWorkspace.sharedWorkspace openURL:url];
	}
}

- (void)newFolder:(id)sender {
	NSURL *url = [self freeURLIn:[self targetFolder] name:@"New Folder"
			extension:nil];
	if ([NSFileManager.defaultManager createDirectoryAtURL:url
			withIntermediateDirectories:NO attributes:nil error:nil]) {
		[self reloadScripts];
		[self selectPath:url.path];
	}
}

- (void)toggleConsole:(id)sender {
	[[SGConsoleController sharedController] toggle];
}

- (void)manageFolders:(id)sender {
	if ([SGScriptFolders edit])
		[self reloadScripts];
}

- (void)openReference:(id)sender {
	[NSWorkspace.sharedWorkspace openURL:
			[NSURL URLWithString:@"https://paperjs.org/reference/global/"]];
}

// As VectorCraft's, after the original Scriptographer's: the Paper.js logo,
// the version that scripts run with, who made it, and links:
- (void)showAbout:(id)sender {
	NSBundle *bundle = [NSBundle bundleForClass:[self class]];
	NSImageView *logo = [NSImageView imageViewWithImage:[[NSImage alloc]
			initWithContentsOfURL:[bundle URLForResource:@"paper-js"
				withExtension:@"png"]]];
	[logo.widthAnchor constraintEqualToConstant:96].active = YES;
	[logo.heightAnchor constraintEqualToConstant:96].active = YES;
	NSBox *tile = [[NSBox alloc] init];
	tile.boxType = NSBoxCustom;
	tile.fillColor = NSColor.whiteColor;
	tile.borderWidth = 0;
	tile.cornerRadius = 8;
	tile.contentViewMargins = NSMakeSize(6, 6);
	tile.contentView = logo;

	NSTextField *title = [NSTextField labelWithString:@"Scriptographer"];
	title.font = [NSFont systemFontOfSize:22 weight:NSFontWeightSemibold];
	NSMutableArray *lines = [NSMutableArray arrayWithArray:@[
		title,
		[NSTextField labelWithString:[NSString stringWithFormat:
				@"Scripting with Paper.js %@", [self paperVersion]]],
		[NSTextField labelWithString:
				@"Paper.js by Jürg Lehni and Jonathan Puckey"]
	]];
	for (NSString *url in @[@"https://paperjs.org",
			@"https://scriptographer.org"]) {
		NSButton *link = [NSButton buttonWithTitle:@"" target:self
				action:@selector(openLink:)];
		link.bordered = NO;
		link.toolTip = url;
		link.attributedTitle = [[NSAttributedString alloc] initWithString:
				[url substringFromIndex:@"https://".length] attributes:@{
					NSForegroundColorAttributeName: NSColor.linkColor
				}];
		[lines addObject:link];
	}
	NSStackView *text = [NSStackView stackViewWithViews:lines];
	text.orientation = NSUserInterfaceLayoutOrientationVertical;
	text.alignment = NSLayoutAttributeLeading;
	[text setCustomSpacing:8 afterView:lines[1]];
	[text setCustomSpacing:8 afterView:lines[2]];

	NSAlert *alert = [[NSAlert alloc] init];
	alert.messageText = @"About Scriptographer";
	alert.icon = [[NSImage alloc] initWithSize:NSMakeSize(1, 1)];
	NSStackView *body = [NSStackView stackViewWithViews:@[tile, text]];
	body.alignment = NSLayoutAttributeTop;
	body.spacing = 16;
	body.frame = NSMakeRect(0, 0, body.fittingSize.width,
			body.fittingSize.height);
	alert.accessoryView = body;
	[alert addButtonWithTitle:@"Close"];
	[alert runModal];
}

- (void)openLink:(NSButton *)sender {
	[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:sender.toolTip]];
}

// The version in the header of the Paper.js that the plugin bundles:
- (NSString *)paperVersion {
	NSURL *url = [[NSBundle bundleForClass:[self class]]
			URLForResource:@"paper-hosted" withExtension:@"js"];
	NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url
			error:nil];
	NSString *header = [[NSString alloc] initWithData:[file
			readDataOfLength:200] encoding:NSUTF8StringEncoding];
	NSRange range = [header rangeOfString:@"(?<=Paper\\.js v)\\S+"
			options:NSRegularExpressionSearch];
	return range.location != NSNotFound
			? [header substringWithRange:range] : @"";
}

// The tool script's options, its `onEditOptions`, as a double-click on its
// tool button opens them in VectorCraft:
- (void)editToolOptions:(id)sender {
	[[SGRuntime sharedRuntime].toolScript callHandler:@"onEditOptions"];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
	if (item.action == @selector(editToolOptions:))
		return [SGRuntime sharedRuntime].toolScript != nil;
	return [super validateMenuItem:item];
}

- (void)updateButtons {
	id item = [self selectedItem];
	_runButton.enabled = _editButton.enabled = [self selectedScript] != nil;
	_revealButton.enabled = item != nil;
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
	[self reloadScripts];
}

#pragma mark - Views

- (NSButton *)buttonWithSymbol:(NSString *)symbol toolTip:(NSString *)toolTip
		action:(SEL)action {
	NSButton *button = [NSButton buttonWithImage:[NSImage
			imageWithSystemSymbolName:symbol accessibilityDescription:toolTip]
			target:self action:action];
	button.bordered = NO;
	button.toolTip = toolTip;
	[button.widthAnchor constraintEqualToConstant:24].active = YES;
	return button;
}

- (void)setupViews {
	// The scripts:
	_outlineView = [[SGOutlineView alloc] init];
	NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"name"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[_outlineView addTableColumn:column];
	_outlineView.outlineTableColumn = column;
	_outlineView.headerView = nil;
	_outlineView.dataSource = self;
	_outlineView.delegate = self;
	_outlineView.target = self;
	_outlineView.doubleAction = @selector(editScript:);
	_outlineView.style = NSTableViewStyleSourceList;
	_outlineView.floatsGroupRows = NO;
	// On the window's or the sidebar's background:
	_outlineView.backgroundColor = NSColor.clearColor;
	NSScrollView *scriptsScroll = [[NSScrollView alloc] init];
	scriptsScroll.documentView = _outlineView;
	scriptsScroll.hasVerticalScroller = YES;
	scriptsScroll.drawsBackground = NO;

	// Scriptographer's buttons, in its groups: execute and stop, edit and show,
	// new script and folder, and the console on the right.
	_runButton = [self buttonWithSymbol:@"play.fill"
			toolTip:@"Execute Script" action:@selector(runScript:)];
	_editButton = [self buttonWithSymbol:@"square.and.pencil"
			toolTip:@"Edit Script" action:@selector(editScript:)];
	_revealButton = [self buttonWithSymbol:@"folder"
			toolTip:@"Show in Finder" action:@selector(revealItem:)];
	NSStackView *buttons = [NSStackView stackViewWithViews:@[
		_runButton,
		[self buttonWithSymbol:@"stop.fill" toolTip:@"Stop Running Scripts"
				action:@selector(stopScripts:)],
		_editButton,
		_revealButton,
		[self buttonWithSymbol:@"doc.badge.plus" toolTip:@"New Script"
				action:@selector(newScript:)],
		[self buttonWithSymbol:@"folder.badge.plus" toolTip:@"New Folder"
				action:@selector(newFolder:)],
		[self buttonWithSymbol:@"terminal" toolTip:@"Show or Hide the Console"
				action:@selector(toggleConsole:)]
	]];
	buttons.spacing = 2;
	[buttons setCustomSpacing:10 afterView:buttons.views[1]];
	[buttons setCustomSpacing:10 afterView:buttons.views[3]];
	[buttons setCustomSpacing:10 afterView:buttons.views[5]];

	[self setContentViews:@[scriptsScroll] buttons:buttons];
}

// The panel's menu, as VectorCraft's, with the tool's options, which it
// opens from the tool's button instead:
- (void)addMenuItems:(NSMenu *)menu {
	[menu addItemWithTitle:@"Manage Script Folders…"
			action:@selector(manageFolders:) keyEquivalent:@""].target = self;
	[menu addItemWithTitle:@"Paper.js Reference…"
			action:@selector(openReference:) keyEquivalent:@""].target = self;
	[menu addItemWithTitle:@"About Scriptographer…"
			action:@selector(showAbout:) keyEquivalent:@""].target = self;
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:@"Tool Options…" action:@selector(editToolOptions:)
			keyEquivalent:@""].target = self;
}

#pragma mark - NSOutlineViewDataSource

- (NSInteger)outlineView:(NSOutlineView *)outlineView
		numberOfChildrenOfItem:(id)item {
	return item ? [_children objectForKey:item].count : _folders.count;
}

- (id)outlineView:(NSOutlineView *)outlineView child:(NSInteger)index
		ofItem:(id)item {
	return item ? [_children objectForKey:item][index] : _folders[index];
}

- (BOOL)outlineView:(NSOutlineView *)outlineView isItemExpandable:(id)item {
	return [_children objectForKey:item] != nil;
}

#pragma mark - NSOutlineViewDelegate

- (NSView *)outlineView:(NSOutlineView *)outlineView
		viewForTableColumn:(NSTableColumn *)column item:(id)item {
	SGScriptCellView *cell = [outlineView makeViewWithIdentifier:@"item"
			owner:self];
	if (!cell) {
		cell = [[SGScriptCellView alloc] init];
		cell.identifier = @"item";
		NSImageView *image = [[NSImageView alloc] init];
		NSTextField *field = [NSTextField labelWithString:@""];
		field.lineBreakMode = NSLineBreakByTruncatingTail;
		for (NSView *view in @[image, field]) {
			view.translatesAutoresizingMaskIntoConstraints = NO;
			[cell addSubview:view];
			[view.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
					.active = YES;
		}
		cell.imageView = image;
		cell.textField = field;
		[image.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor]
				.active = YES;
		[image.widthAnchor constraintEqualToConstant:16].active = YES;
		[field.leadingAnchor constraintEqualToAnchor:image.trailingAnchor
				constant:4].active = YES;
		[field.trailingAnchor constraintLessThanOrEqualToAnchor:
				cell.trailingAnchor].active = YES;
	}
	SGRuntime *runtime = [SGRuntime sharedRuntime];
	NSString *symbol;
	cell.isRunning = cell.isActiveTool = NO;
	if ([item isKindOfClass:[SGFolder class]]) {
		cell.textField.stringValue = [item name];
		symbol = [item isSealed] ? @"lock" : @"folder";
	} else if ([_children objectForKey:item]) {
		cell.textField.stringValue = [item lastPathComponent];
		symbol = @"folder";
	} else {
		// Scripts with their extension, as Scriptographer lists them:
		NSURL *url = item;
		cell.textField.stringValue = url.lastPathComponent;
		// Tool scripts have a pencil:
		cell.isActiveTool = [url isEqual:runtime.toolScript.url];
		cell.isRunning = [runtime isScriptRunningAtURL:url];
		symbol = cell.isActiveTool || [self isTool:url] ? @"pencil" : @"doc";
	}
	cell.imageView.image = [NSImage imageWithSystemSymbolName:symbol
			accessibilityDescription:nil];
	[cell updateColors];
	return cell;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification {
	[self updateButtons];
}

@end
