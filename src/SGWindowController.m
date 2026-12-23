//
//  SGWindowController.m
//  Scriptographer for Glyphs
//

#import "SGWindowController.h"
#import "SGConsoleController.h"
#import "SGRuntime.h"
#import "SGScript.h"
#import "SGScriptFolders.h"
#import "SGScriptTool.h"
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

// A second click on the name of the selected row renames it, as in the Finder,
// once it's clear that it isn't a double-click, which edits the script:
- (void)mouseDown:(NSEvent *)event {
	[NSObject cancelPreviousPerformRequestsWithTarget:self.target
			selector:@selector(renameItem:) object:self];
	NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow
			fromView:nil]];
	NSTextField *name = row >= 0 && row == self.selectedRow
			&& event.clickCount == 1
			? [[self viewAtColumn:0 row:row makeIfNecessary:NO] textField]
			: nil;
	BOOL isOnName = name && NSPointInRect([name convertPoint:
			event.locationInWindow fromView:nil], name.bounds);
	[super mouseDown:event];
	if (isOnName) {
		[self.target performSelector:@selector(renameItem:) withObject:self
				afterDelay:NSEvent.doubleClickInterval];
	}
}

@end

// A row of the tree: scripts have a button that runs them, or stops them while
// they run, in the accent colour, but not when selected, on the accent colour.
@interface SGScriptCellView : NSTableCellView
@property (nonatomic) NSButton *button;
@property (nonatomic) BOOL isRunning;
- (void)updateButton;
@end

@implementation SGScriptCellView

- (void)setBackgroundStyle:(NSBackgroundStyle)style {
	[super setBackgroundStyle:style];
	[self updateButton];
}

- (void)updateButton {
	BOOL isSelected = self.backgroundStyle == NSBackgroundStyleEmphasized;
	NSString *toolTip = self.isRunning ? @"Stop Script" : @"Execute Script";
	self.button.image = [NSImage imageWithSystemSymbolName:
			self.isRunning ? @"stop.fill" : @"play.fill"
			accessibilityDescription:toolTip];
	self.button.toolTip = toolTip;
	self.button.contentTintColor = isSelected ? nil : self.isRunning
			? NSColor.controlAccentColor : NSColor.tertiaryLabelColor;
}

@end

@interface SGWindowController () <NSOutlineViewDataSource,
		NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate,
		NSWindowDelegate>
@end

@implementation SGWindowController {
	NSArray<SGFolder *> *_folders;
	// The tree's items: the folders, and the URLs of their folders and
	// scripts, the same objects across reloads, so the tree keeps what's open:
	NSMutableDictionary<NSString *, NSURL *> *_items;
	NSMapTable<id, NSArray *> *_children;
	SGOutlineView *_outlineView;
	NSButton *_runButton, *_editButton, *_revealButton;
	// The item whose name is edited in place:
	id _renamedItem;
}

// Scriptographer's menu in the Window menu, as in the other hosts and 2.9:
+ (void)addMenu {
	NSMenu *windows = [NSApp windowsMenu];
	if (!windows)
		return;
	NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Scriptographer"];
	[menu addItemWithTitle:@"" action:@selector(toggleMainPanel:)
			keyEquivalent:@""].target = self;
	[menu addItemWithTitle:@"" action:@selector(toggleConsolePanel:)
			keyEquivalent:@""].target = self;
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:@"Stop Running Scripts" action:@selector(stopScripts:)
			keyEquivalent:@""].target = [self sharedController];
	[menu addItem:[NSMenuItem separatorItem]];
	[[self sharedController] addSharedItems:menu];
	[windows addItem:[NSMenuItem separatorItem]];
	[windows addItemWithTitle:@"Scriptographer" action:nil
			keyEquivalent:@""].submenu = menu;
	// Made now, to keep what the scripts print from the start:
	[SGConsoleController sharedController];
}

// The panels' items say what they do, by whether the panel shows:
+ (BOOL)validateMenuItem:(NSMenuItem *)item {
	if (item.action == @selector(toggleMainPanel:)) {
		item.title = [self sharedController].isShown
				? @"Hide Main Palette" : @"Show Main Palette";
	} else if (item.action == @selector(toggleConsolePanel:)) {
		item.title = [SGConsoleController sharedController].isShown
				? @"Hide Console Palette" : @"Show Console Palette";
	}
	return YES;
}

+ (void)toggleMainPanel:(id)sender {
	[[self sharedController] toggle];
}

+ (void)toggleConsolePanel:(id)sender {
	[[SGConsoleController sharedController] toggle];
}

+ (void)runInitScripts {
	SGWindowController *controller = [self sharedController];
	[[SGRuntime sharedRuntime] runInitScriptsIn:
			[controller->_folders valueForKey:@"url"]];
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
			[SGScriptTool updateButtons];
		};
		// The folders are listed again when Glyphs comes to the front:
		[NSNotificationCenter.defaultCenter addObserver:self
				selector:@selector(reloadScripts)
				name:NSApplicationDidBecomeActiveNotification object:nil];
	}
	return self;
}

#pragma mark - Folders

- (SGFolder *)folderAtPath:(NSString *)path {
	for (SGFolder *folder in _folders) {
		if ([folder.url.path isEqualToString:path])
			return folder;
	}
	return nil;
}

// The folders that show, in their order, the same objects across reloads, so
// the tree keeps what's open:
- (NSArray<SGFolder *> *)loadFolders {
	NSMutableArray *folders = [NSMutableArray array];
	for (SGFolder *loaded in [SGScriptFolders load]) {
		if (loaded.isVisible) {
			SGFolder *folder = [self folderAtPath:loaded.url.path] ?: loaded;
			folder.name = loaded.name;
			[folders addObject:folder];
		}
	}
	return folders;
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

// Not while a name is edited, which a reload would end:
- (void)reloadScripts {
	if (_renamedItem)
		return;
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
	if (_renamedItem)
		return;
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
	id item = (id)[self folderAtPath:path] ?: _items[path];
	if (!item)
		return;
	// Its folders open:
	NSMutableArray *parents = [NSMutableArray array];
	for (NSURL *url = [item isKindOfClass:[NSURL class]]
				? [item URLByDeletingLastPathComponent] : nil;
			url.path.length > 1; url = url.URLByDeletingLastPathComponent) {
		id parent = (id)[self folderAtPath:url.path] ?: _items[url.path];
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
	if (url)
		[[SGRuntime sharedRuntime] runScriptAtURL:url];
}

// Runs or stops the script of a row's button, which needn't be selected:
- (void)toggleScript:(NSButton *)button {
	NSURL *url = [_outlineView itemAtRow:[_outlineView rowForView:button]];
	SGRuntime *runtime = [SGRuntime sharedRuntime];
	if ([runtime isScriptRunningAtURL:url])
		[runtime stopScriptAtURL:url];
	else
		[runtime runScriptAtURL:url];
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

// Renames in place, as the Finder does: the row's name becomes editable,
// selected without its extension. Return or clicking away renames, Escape
// keeps the name, see controlTextDidEndEditing:
- (void)renameItem:(id)sender {
	id item = [self selectedItem];
	// Nothing changes in the Examples, also by a click on a name:
	if ([self folderOf:item].isSealed)
		return;
	NSInteger row = [_outlineView rowForItem:item];
	NSTableCellView *cell = row >= 0
			? [_outlineView viewAtColumn:0 row:row makeIfNecessary:NO] : nil;
	if (!cell)
		return;
	_renamedItem = item;
	NSTextField *field = cell.textField;
	field.editable = YES;
	field.delegate = self;
	[_outlineView.window makeFirstResponder:field];
	NSString *name = field.stringValue;
	field.currentEditor.selectedRange = NSMakeRange(0, [self selectedScript]
			? name.stringByDeletingPathExtension.length : name.length);
}

// Script folders are renamed in the list, as Manage Script Folders does, the
// others on disk, scripts keeping their extension, so they stay in the tree.
// Returns whether the name changed:
- (BOOL)rename:(id)item to:(NSString *)name {
	if ([item isKindOfClass:[SGFolder class]]) {
		if ([name isEqualToString:[item name]])
			return NO;
		[SGScriptFolders setName:name ofFolderAtURL:[item url]];
		[self reloadScripts];
		return YES;
	}
	NSURL *url = item;
	if (![_children objectForKey:url] && !name.pathExtension.length)
		name = [name stringByAppendingPathExtension:url.pathExtension];
	if ([name isEqualToString:url.lastPathComponent])
		return NO;
	NSURL *newURL = [url.URLByDeletingLastPathComponent
			URLByAppendingPathComponent:name];
	NSError *error = nil;
	if (![NSFileManager.defaultManager moveItemAtURL:url toURL:newURL
			error:&error]) {
		[[NSAlert alertWithError:error] runModal];
		return NO;
	}
	[self reloadScripts];
	[self selectPath:newURL.path];
	return YES;
}

// Copies the script next to it, named as the Finder names copies:
- (void)duplicateScript:(id)sender {
	NSURL *url = [self selectedScript];
	NSURL *copy = [self freeURLIn:url.URLByDeletingLastPathComponent
			name:[url.lastPathComponent.stringByDeletingPathExtension
				stringByAppendingString:@" copy"]
			extension:url.pathExtension];
	NSError *error = nil;
	if (![NSFileManager.defaultManager copyItemAtURL:url toURL:copy
			error:&error]) {
		[[NSAlert alertWithError:error] runModal];
		return;
	}
	[self reloadScripts];
	[self selectPath:copy.path];
}

// Into the Trash, without asking, as the Finder can put it back:
- (void)trashItem:(id)sender {
	NSError *error = nil;
	if (![NSFileManager.defaultManager trashItemAtURL:[self selectedItem]
			resultingItemURL:nil error:&error]) {
		[[NSAlert alertWithError:error] runModal];
		return;
	}
	[self reloadScripts];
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

	NSStackView *body = [NSStackView stackViewWithViews:@[tile, text]];
	body.alignment = NSLayoutAttributeTop;
	body.spacing = 16;

	// A dialog of its own, as Script Folders, which sizes to its content, as
	// an alert's accessory view doesn't:
	NSButton *close = [NSButton buttonWithTitle:@"Close" target:NSApp
			action:@selector(stopModal)];
	close.keyEquivalent = @"\r";
	NSStackView *buttons = [[NSStackView alloc] init];
	[buttons addView:close inGravity:NSStackViewGravityTrailing];
	NSStackView *content = [NSStackView stackViewWithViews:@[body, buttons]];
	content.orientation = NSUserInterfaceLayoutOrientationVertical;
	content.alignment = NSLayoutAttributeLeading;
	content.spacing = 20;
	content.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
	for (NSView *view in @[body, buttons]) {
		[view.widthAnchor constraintEqualToAnchor:content.widthAnchor
				constant:-40].active = YES;
	}
	NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSZeroRect
			styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered
			defer:NO];
	panel.title = @"About Scriptographer";
	panel.contentView = content;
	[panel center];
	[NSApp runModalForWindow:panel];
	[panel orderOut:nil];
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

// The selected tool's options, its script's `onEditOptions`, as a
// double-click on its tool button opens them in VectorCraft:
- (void)editToolOptions:(id)sender {
	[[SGScriptTool activeScript] callHandler:@"onEditOptions"];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
	SEL action = item.action;
	if (action == @selector(editToolOptions:))
		return [SGScriptTool activeScript] != nil;
	// Nothing changes in the Examples:
	if (action == @selector(newScript:) || action == @selector(newFolder:)
			|| action == @selector(renameItem:)
			|| action == @selector(duplicateScript:)
			|| action == @selector(trashItem:))
		return ![self folderOf:[self selectedItem]].isSealed;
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
	_outlineView.menu = [[NSMenu alloc] init];
	_outlineView.menu.delegate = self;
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
	[self addSharedItems:menu];
	[menu addItem:[NSMenuItem separatorItem]];
	[menu addItemWithTitle:@"Tool Options…" action:@selector(editToolOptions:)
			keyEquivalent:@""].target = self;
}

// The items that the panel's menu shares with the Window menu's:
- (void)addSharedItems:(NSMenu *)menu {
	[menu addItemWithTitle:@"Manage Script Folders…"
			action:@selector(manageFolders:) keyEquivalent:@""].target = self;
	[menu addItemWithTitle:@"Paper.js Reference…"
			action:@selector(openReference:) keyEquivalent:@""].target = self;
	[menu addItemWithTitle:@"About Scriptographer…"
			action:@selector(showAbout:) keyEquivalent:@""].target = self;
}

#pragma mark - NSMenuDelegate

// The tree's menu, the same in all hosts, for what's right-clicked, which gets
// selected first. The script folders can't be trashed here, as Manage Script
// Folders sets them:
- (void)menuNeedsUpdate:(NSMenu *)menu {
	[menu removeAllItems];
	NSInteger row = _outlineView.clickedRow;
	if (row < 0)
		return;
	[_outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:row]
			byExtendingSelection:NO];
	id item = [_outlineView itemAtRow:row];
	NSURL *script = [self selectedScript];
	void (^add)(NSString *, SEL) = ^(NSString *title, SEL action) {
		[menu addItemWithTitle:title action:action keyEquivalent:@""]
				.target = self;
	};
	if (script) {
		add(@"Run", @selector(runScript:));
		add(@"Edit", @selector(editScript:));
		add(@"Reveal in Finder", @selector(revealItem:));
		add(@"Rename…", @selector(renameItem:));
		add(@"Duplicate", @selector(duplicateScript:));
		add(@"Move to Trash", @selector(trashItem:));
		[menu addItem:[NSMenuItem separatorItem]];
	}
	add(@"New Script…", @selector(newScript:));
	add(@"New Folder…", @selector(newFolder:));
	if (script)
		return;
	add(@"Reveal in Finder", @selector(revealItem:));
	add(@"Rename…", @selector(renameItem:));
	if ([item isKindOfClass:[SGFolder class]]) {
		[menu addItem:[NSMenuItem separatorItem]];
		add(@"Manage Script Folders…", @selector(manageFolders:));
	} else {
		add(@"Move to Trash", @selector(trashItem:));
	}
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
		NSButton *button = [self buttonWithSymbol:@"play.fill"
				toolTip:@"Execute Script" action:@selector(toggleScript:)];
		for (NSView *view in @[image, field, button]) {
			view.translatesAutoresizingMaskIntoConstraints = NO;
			[cell addSubview:view];
			[view.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
					.active = YES;
		}
		cell.imageView = image;
		cell.textField = field;
		cell.button = button;
		[image.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor]
				.active = YES;
		[image.widthAnchor constraintEqualToConstant:16].active = YES;
		[field.leadingAnchor constraintEqualToAnchor:image.trailingAnchor
				constant:4].active = YES;
		[field.trailingAnchor constraintLessThanOrEqualToAnchor:
				button.leadingAnchor].active = YES;
		[button.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor]
				.active = YES;
		// Its image alone would leave little to click on:
		[button.heightAnchor constraintEqualToAnchor:cell.heightAnchor]
				.active = YES;
	}
	NSString *symbol;
	BOOL isScript = NO;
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
		isScript = YES;
		cell.isRunning = [[SGRuntime sharedRuntime] isScriptRunningAtURL:url];
		// Tool scripts have a pencil:
		symbol = [self isTool:url] ? @"pencil" : @"doc";
	}
	cell.imageView.image = [NSImage imageWithSystemSymbolName:symbol
			accessibilityDescription:nil];
	cell.button.hidden = !isScript;
	[cell updateButton];
	return cell;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification {
	[self updateButtons];
}

#pragma mark - NSTextFieldDelegate

// Escape keeps the name:
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView
		doCommandBySelector:(SEL)command {
	if (command != @selector(cancelOperation:))
		return NO;
	_renamedItem = nil;
	[_outlineView.window makeFirstResponder:_outlineView];
	return YES;
}

- (void)controlTextDidEndEditing:(NSNotification *)notification {
	NSTextField *field = notification.object;
	field.editable = NO;
	id item = _renamedItem;
	_renamedItem = nil;
	NSString *name = [field.stringValue stringByTrimmingCharactersInSet:
			NSCharacterSet.whitespaceCharacterSet];
	// The name as it was, when it stays:
	if (!item || !name.length || ![self rename:item to:name])
		[self reloadData];
}

@end
