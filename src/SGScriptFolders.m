//
//  SGScriptFolders.m
//  Scriptographer for Glyphs
//

#import "SGScriptFolders.h"

// The folders, in the tree's order, by name, path, whether visible, and
// whether sealed, which the Examples are, kept without their path, as it's
// the plugin's:
static NSString *const foldersKey = @"Scriptographer Script Folders";
// What earlier versions kept: the paths of the folders the user added, after
// the Examples and My Scripts:
static NSString *const legacyFoldersKey = @"Scriptographer Folders";

@implementation SGFolder
@end

@interface SGScriptFolders () <NSTextFieldDelegate>
@end

@implementation SGScriptFolders {
	NSMutableArray<SGFolder *> *_folders;
	NSPanel *_panel;
	NSGridView *_grid;
}

+ (NSURL *)myScriptsURL {
	NSURL *support = [[NSFileManager.defaultManager
			URLsForDirectory:NSApplicationSupportDirectory
			inDomains:NSUserDomainMask] firstObject];
	NSURL *url = [support URLByAppendingPathComponent:@"Scriptographer/Scripts"
			isDirectory:YES];
	[NSFileManager.defaultManager createDirectoryAtURL:url
			withIntermediateDirectories:YES attributes:nil error:nil];
	return url;
}

+ (NSURL *)examplesURL {
	return [[NSBundle bundleForClass:self] URLForResource:@"Examples"
			withExtension:nil];
}

+ (NSArray<SGFolder *> *)load {
	NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
	NSArray<NSDictionary *> *entries = [defaults arrayForKey:foldersKey];
	if (!entries) {
		NSMutableArray *list = [NSMutableArray arrayWithArray:@[
			@{ @"name": @"Examples", @"visible": @YES, @"sealed": @YES },
			@{ @"name": @"My Scripts", @"path": [self myScriptsURL].path,
				@"visible": @YES }
		]];
		for (NSString *path in [defaults stringArrayForKey:legacyFoldersKey]) {
			[list addObject:@{ @"name": path.lastPathComponent, @"path": path,
					@"visible": @YES }];
		}
		entries = list;
	}
	NSMutableArray *folders = [NSMutableArray array];
	for (NSDictionary *entry in entries) {
		SGFolder *folder = [[SGFolder alloc] init];
		folder.name = entry[@"name"];
		folder.isVisible = [entry[@"visible"] boolValue];
		folder.isSealed = [entry[@"sealed"] boolValue];
		folder.url = folder.isSealed ? [self examplesURL]
				: [NSURL fileURLWithPath:entry[@"path"] isDirectory:YES];
		[folders addObject:folder];
	}
	return folders;
}

+ (void)save:(NSArray<SGFolder *> *)folders {
	NSMutableArray *entries = [NSMutableArray array];
	for (SGFolder *folder in folders) {
		NSMutableDictionary *entry = [@{
			@"name": folder.name,
			@"visible": @(folder.isVisible)
		} mutableCopy];
		if (folder.isSealed)
			entry[@"sealed"] = @YES;
		else
			entry[@"path"] = folder.url.path;
		[entries addObject:entry];
	}
	NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
	[defaults setObject:entries forKey:foldersKey];
	[defaults removeObjectForKey:legacyFoldersKey];
}

+ (void)setName:(NSString *)name ofFolderAtURL:(NSURL *)url {
	NSArray<SGFolder *> *folders = [self load];
	for (SGFolder *folder in folders) {
		if (!folder.isSealed && [folder.url.path isEqualToString:url.path])
			folder.name = name;
	}
	[self save:folders];
}

#pragma mark - Dialog

+ (BOOL)edit {
	SGScriptFolders *dialog = [[self alloc] init];
	dialog->_folders = [[self load] mutableCopy];
	return [dialog run];
}

- (BOOL)run {
	_panel = [[NSPanel alloc] initWithContentRect:NSZeroRect
			styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered
			defer:NO];
	_panel.title = @"Script Folders";
	_grid = [NSGridView gridViewWithViews:@[]];
	_grid.rowSpacing = 6;
	_grid.columnSpacing = 8;
	_grid.yPlacement = NSGridCellPlacementCenter;

	NSButton *add = [NSButton buttonWithTitle:@"Add Folder…" target:self
			action:@selector(addFolder:)];
	NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self
			action:@selector(cancel:)];
	cancel.keyEquivalent = @"\e";
	NSButton *ok = [NSButton buttonWithTitle:@"OK" target:self
			action:@selector(confirm:)];
	ok.keyEquivalent = @"\r";
	// Add Folder… goes with the list, the dialog's buttons below it:
	NSStackView *buttons = [[NSStackView alloc] init];
	[buttons addView:cancel inGravity:NSStackViewGravityTrailing];
	[buttons addView:ok inGravity:NSStackViewGravityTrailing];

	NSStackView *content = [NSStackView stackViewWithViews:@[_grid, add,
			buttons]];
	content.orientation = NSUserInterfaceLayoutOrientationVertical;
	content.alignment = NSLayoutAttributeLeading;
	content.spacing = 12;
	[content setCustomSpacing:24 afterView:add];
	content.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
	[buttons.widthAnchor constraintEqualToAnchor:content.widthAnchor
			constant:-40].active = YES;
	_panel.contentView = content;
	[self updateRows];
	[_panel center];
	BOOL isConfirmed = [NSApp runModalForWindow:_panel] == NSModalResponseOK;
	[_panel orderOut:nil];
	if (isConfirmed)
		[SGScriptFolders save:_folders];
	return isConfirmed;
}

- (NSButton *)buttonWithSymbol:(NSString *)symbol toolTip:(NSString *)toolTip
		action:(SEL)action row:(NSUInteger)row enabled:(BOOL)enabled {
	NSButton *button = [NSButton buttonWithImage:[NSImage
			imageWithSystemSymbolName:symbol accessibilityDescription:toolTip]
			target:self action:action];
	button.bordered = NO;
	button.toolTip = toolTip;
	button.tag = row;
	button.enabled = enabled;
	[button.widthAnchor constraintEqualToConstant:22].active = YES;
	return button;
}

// A row for each folder: whether it shows, its name, its path, and buttons
// to choose another, move it and remove it. The Examples' name and path
// don't change, and they stay:
- (void)updateRows {
	while (_grid.numberOfRows)
		[_grid removeRowAtIndex:0];
	NSUInteger count = _folders.count;
	for (NSUInteger i = 0; i < count; i++) {
		SGFolder *folder = _folders[i];
		NSTextField *name;
		if (folder.isSealed) {
			name = [NSTextField labelWithString:folder.name];
		} else {
			name = [NSTextField textFieldWithString:folder.name];
			name.tag = i;
			name.delegate = self;
		}
		[name.widthAnchor constraintEqualToConstant:140].active = YES;
		NSTextField *path = [NSTextField labelWithString:folder.url.path];
		path.textColor = NSColor.secondaryLabelColor;
		path.lineBreakMode = NSLineBreakByTruncatingHead;
		path.toolTip = folder.url.path;
		[path.widthAnchor constraintEqualToConstant:220].active = YES;
		NSButton *choose = [NSButton buttonWithTitle:@"Choose…" target:self
				action:@selector(chooseFolder:)];
		choose.tag = i;
		choose.enabled = !folder.isSealed;
		[_grid addRowWithViews:@[
			[self buttonWithSymbol:folder.isVisible ? @"eye" : @"eye.slash"
					toolTip:@"Show" action:@selector(toggleVisible:) row:i
					enabled:YES],
			name, path, choose,
			[self buttonWithSymbol:@"chevron.up" toolTip:@"Move Up"
					action:@selector(moveUp:) row:i enabled:i > 0],
			[self buttonWithSymbol:@"chevron.down" toolTip:@"Move Down"
					action:@selector(moveDown:) row:i enabled:i + 1 < count],
			[self buttonWithSymbol:@"trash" toolTip:@"Remove"
					action:@selector(removeFolder:) row:i
					enabled:!folder.isSealed]
		]];
	}
	// The panel fits its rows, also as they're added and removed:
	[_panel setContentSize:_panel.contentView.fittingSize];
}

- (void)controlTextDidChange:(NSNotification *)notification {
	NSTextField *field = notification.object;
	_folders[field.tag].name = field.stringValue;
}

- (void)toggleVisible:(NSButton *)sender {
	SGFolder *folder = _folders[sender.tag];
	folder.isVisible = !folder.isVisible;
	[self updateRows];
}

- (void)moveUp:(NSButton *)sender {
	[_folders exchangeObjectAtIndex:sender.tag withObjectAtIndex:sender.tag - 1];
	[self updateRows];
}

- (void)moveDown:(NSButton *)sender {
	[_folders exchangeObjectAtIndex:sender.tag withObjectAtIndex:sender.tag + 1];
	[self updateRows];
}

- (void)removeFolder:(NSButton *)sender {
	[_folders removeObjectAtIndex:sender.tag];
	[self updateRows];
}

- (NSURL *)pickFolder {
	NSOpenPanel *panel = [NSOpenPanel openPanel];
	panel.canChooseFiles = NO;
	panel.canChooseDirectories = YES;
	panel.canCreateDirectories = YES;
	return [panel runModal] == NSModalResponseOK ? panel.URL : nil;
}

- (void)chooseFolder:(NSButton *)sender {
	NSURL *url = [self pickFolder];
	if (url) {
		_folders[sender.tag].url = url;
		[self updateRows];
	}
}

- (void)addFolder:(id)sender {
	NSURL *url = [self pickFolder];
	if (url) {
		SGFolder *folder = [[SGFolder alloc] init];
		folder.name = url.lastPathComponent;
		folder.url = url;
		folder.isVisible = YES;
		[_folders addObject:folder];
		[self updateRows];
	}
}

- (void)cancel:(id)sender {
	[NSApp stopModalWithCode:NSModalResponseCancel];
}

- (void)confirm:(id)sender {
	[_panel makeFirstResponder:nil];
	[NSApp stopModalWithCode:NSModalResponseOK];
}

@end
