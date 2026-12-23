// Tests the script panel outside Glyphs, in its own window. Run by `make test`
// with CFFIXED_USER_HOME in build/, so My Scripts is made there.

#import <Cocoa/Cocoa.h>
#import "../src/SGScriptFolders.h"
#import "../src/SGWindowController.h"

static int failures = 0;

#define CHECK(condition) do { \
	if (!(condition)) { \
		fprintf(stderr, "%s:%d: failed: %s\n", __FILE__, __LINE__, #condition); \
		failures++; \
	} \
} while (0)

static NSOutlineView *findTree(NSView *view) {
	if ([view isKindOfClass:[NSOutlineView class]])
		return (NSOutlineView *)view;
	for (NSView *child in view.subviews) {
		NSOutlineView *tree = findTree(child);
		if (tree)
			return tree;
	}
	return nil;
}

// Lists the folders again, as when the app comes to the front:
static void activate(void) {
	[NSNotificationCenter.defaultCenter
			postNotificationName:NSApplicationDidBecomeActiveNotification
			object:NSApp];
}

int main(void) {
	@autoreleasepool {
		[NSApplication sharedApplication];
		NSOutlineView *tree = findTree([SGWindowController sharedController]
				.window.contentView);
		// Examples and My Scripts, closed:
		CHECK(tree.numberOfRows == 2);

		// Open folders stay open when they're listed again, closed ones closed:
		[tree expandItem:[tree itemAtRow:0]];
		NSInteger count = tree.numberOfRows;
		CHECK(count > 2);
		activate();
		CHECK(tree.numberOfRows == count);
		CHECK([tree isItemExpanded:[tree itemAtRow:0]]);
		[tree collapseItem:[tree itemAtRow:0]];
		activate();
		CHECK(tree.numberOfRows == 2);

		// What changed on disk shows in an open folder:
		NSURL *script = [[SGScriptFolders myScriptsURL]
				URLByAppendingPathComponent:@"Panel Test.js"];
		[tree expandItem:[tree itemAtRow:1]];
		count = tree.numberOfRows;
		[@"" writeToURL:script atomically:YES encoding:NSUTF8StringEncoding
				error:nil];
		activate();
		CHECK(tree.numberOfRows == count + 1);
		[NSFileManager.defaultManager removeItemAtURL:script error:nil];
		activate();
		CHECK(tree.numberOfRows == count);
		CHECK([tree isItemExpanded:[tree itemAtRow:1]]);
	}
	if (failures)
		fprintf(stderr, "%d failed\n", failures);
	else
		printf("panel: all passed\n");
	return failures ? 1 : 0;
}
