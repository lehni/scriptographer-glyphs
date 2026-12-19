//
//  SGScriptTool.m
//  Scriptographer for Glyphs
//

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <GlyphsCore/GlyphsCore.h>
#import <GlyphsApp/GlyphsApp.h>
#import <GlyphsApp/GSToolSelect.h>
#import "SGScriptTool.h"
#import "SGRuntime.h"
#import "SGScript.h"
#import "SGWindowController.h"

// The classes of the scripts' buttons by their scripts' paths, kept once
// made, so a script that runs again gets its button back in its place:
static NSMutableDictionary<NSString *, Class> *buttonClasses;

@implementation SGScriptTool {
	NSImage *_icon;
	// The layer of the current drag and its shapes before, to make the whole
	// drag one undo step:
	GSLayer *_dragLayer;
	NSArray<GSShape *> *_dragShapes;
	NSUInteger _dragEditCount;
}

- (instancetype)init {
	self = [super init];
	if (self) {
		_icon = [[NSImage imageWithSystemSymbolName:@"scribble.variable"
				accessibilityDescription:@"Script"]
				imageWithSymbolConfiguration:[NSImageSymbolConfiguration
					configurationWithPointSize:17 weight:NSFontWeightRegular]];
		_icon.template = YES;
		[self hideNodes];
		static dispatch_once_t once;
		dispatch_once(&once, ^{
			dispatch_async(dispatch_get_main_queue(), ^{
				[SGPanelController addSections];
				[SGWindowController addMenu];
				[SGWindowController runInitScripts];
			});
		});
	}
	return self;
}

// Paths show as outlines while scripts draw, without their nodes and
// handles, as in Scriptographer. Glyphs draws them by its `_showNodes`, which
// it sets from View › Show Nodes, not by asking `showNodes`:
- (void)hideNodes {
	[self setValue:@NO forKey:@"showNodes"];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
		change:(NSDictionary *)change context:(void *)context {
	[super observeValueForKeyPath:keyPath ofObject:object change:change
			context:context];
	[self hideNodes];
}

- (NSUInteger)interfaceVersion {
	return 1;
}

- (NSUInteger)groupID {
	return 60;
}

// The file of the button's script, nil for the console's:
- (NSURL *)scriptURL {
	return nil;
}

- (SGScript *)toolScript {
	SGRuntime *runtime = [SGRuntime sharedRuntime];
	NSURL *url = [self scriptURL];
	return url ? [runtime scriptAtURL:url] : runtime.console;
}

- (NSString *)title {
	NSURL *url = [self scriptURL];
	return url ? url.lastPathComponent.stringByDeletingPathExtension
			: @"Console";
}

#pragma mark - Buttons

// A button's class, a subclass for the script at `url`, each in a group of
// its own, so it shows beside the others, in the order they were made:
+ (Class)buttonClassOfURL:(NSURL *)url {
	if (!buttonClasses)
		buttonClasses = [NSMutableDictionary dictionary];
	Class buttonClass = buttonClasses[url.path];
	if (!buttonClass) {
		NSUInteger index = buttonClasses.count + 1;
		NSString *name = [NSString stringWithFormat:@"SGScriptTool%lu",
				(unsigned long)index];
		buttonClass = objc_allocateClassPair(self, name.UTF8String, 0);
		class_addMethod(buttonClass, @selector(scriptURL),
				imp_implementationWithBlock(^NSURL *(id tool) {
					return url;
				}), "@@:");
		class_addMethod(buttonClass, @selector(groupID),
				imp_implementationWithBlock(^NSUInteger(id tool) {
					return 60 + index;
				}), "Q@:");
		objc_registerClassPair(buttonClass);
		buttonClasses[url.path] = buttonClass;
	}
	return buttonClass;
}

+ (NSArray<GSWindowController *> *)windowControllers {
	NSMutableArray *controllers = [NSMutableArray array];
	for (NSDocument *document in
			NSDocumentController.sharedDocumentController.documents) {
		for (NSWindowController *controller in document.windowControllers) {
			if ([controller isKindOfClass:[GSWindowController class]])
				[controllers addObject:controller];
		}
	}
	return controllers;
}

+ (GSWindowController *)currentWindowController {
	GSDocument *document = (GSDocument *)
			[[NSDocumentController sharedDocumentController] currentDocument];
	return [document isKindOfClass:[GSDocument class]]
			? document.windowController : nil;
}

// Through Glyphs' list of tool classes, which windows opened later use too,
// and its reload of each window's tools, which rebuilds the toolbar from them:
+ (void)updateButtons {
	NSMutableArray<Class> *classes = GSPluginHandler.sharedHandler.toolClasses;
	NSMutableArray<Class> *shown = [NSMutableArray array];
	for (SGScript *script in [SGRuntime sharedRuntime].toolScripts)
		[shown addObject:[self buttonClassOfURL:script.url]];
	NSMutableArray<Class> *added = [NSMutableArray array];
	for (Class buttonClass in shown) {
		if (![classes containsObject:buttonClass])
			[added addObject:buttonClass];
	}
	NSMutableArray<Class> *removed = [NSMutableArray array];
	for (Class buttonClass in buttonClasses.allValues) {
		if ([classes containsObject:buttonClass]
				&& ![shown containsObject:buttonClass])
			[removed addObject:buttonClass];
	}
	if (!added.count && !removed.count)
		return;
	[classes addObjectsFromArray:added];
	[classes removeObjectsInArray:removed];
	for (GSWindowController *controller in [self windowControllers]) {
		if (removed.count) {
			// A removed button that's selected hands over to Glyphs' select
			// tool first:
			if ([removed containsObject:[controller.selectedTool class]])
				[controller setToolForClass:[GSToolSelect class]];
			NSMutableArray *tools = [controller.toolInstances mutableCopy];
			[tools filterUsingPredicate:[NSPredicate predicateWithBlock:
					^BOOL(id tool, NSDictionary *bindings) {
				return ![removed containsObject:[tool class]];
			}]];
			controller.toolInstances = (NSArray<GlyphsTool> *)tools;
		}
		[controller reloadToolPlugins:added];
	}
	// As the Script tool was when its script ran:
	if (added.count)
		[[self currentWindowController] setToolForClass:added.lastObject];
}

+ (SGScript *)activeScript {
	id tool = [self currentWindowController].selectedTool;
	return [tool isKindOfClass:self] ? [tool toolScript] : nil;
}

- (NSImage *)toolBarIcon {
	return _icon;
}

// The paths that scripts selected, with their nodes, and the handles of the
// selected segments with the lines to them, while the tool hides Glyphs' own.
// Then the scripts' overlays over them, in the layer's coordinates:
- (void)drawForegroundForLayer:(GSLayer *)layer options:(NSDictionary *)options {
	double scale = [options[@"Scale"] doubleValue] ?: 1;
	// Not of locked paths, as what effects draw, which can't be edited:
	for (GSShape *shape in layer.shapes) {
		if ([shape isKindOfClass:[GSPath class]] && !shape.locked)
			[self drawSelectionOfPath:(GSPath *)shape layer:layer scale:scale];
	}
	[[SGRuntime sharedRuntime] drawOverlaysInContext:
			NSGraphicsContext.currentContext.CGContext scale:scale];
}

- (void)drawSelectionOfPath:(GSPath *)path layer:(GSLayer *)layer
		scale:(double)scale {
	NSArray<GSNode *> *nodes = path.nodes;
	NSUInteger count = nodes.count;
	BOOL isPathSelected = [layer selectionContainsObject:path];
	BOOL (^isSelected)(NSInteger) = ^BOOL(NSInteger i) {
		return isPathSelected || [layer selectionContainsObject:nodes[i]];
	};
	BOOL hasSelection = NO;
	for (NSUInteger i = 0; i < count && !hasSelection; i++)
		hasSelection = isSelected(i);
	if (!hasSelection)
		return;
	// A handle shows when it or its node is selected, the node being the
	// next on-curve one in the direction away from the other handle:
	NSMutableIndexSet *handles = [NSMutableIndexSet indexSet];
	NSBezierPath *lines = [NSBezierPath bezierPath];
	for (NSUInteger i = 0; i < count; i++) {
		if (nodes[i].type != GSNodeTypeOffCurve)
			continue;
		NSInteger step = nodes[(i + count - 1) % count].type
				== GSNodeTypeOffCurve ? 1 : -1;
		NSUInteger node = (i + count + step) % count;
		if (isSelected(i) || isSelected(node)) {
			[handles addIndex:i];
			[lines moveToPoint:nodes[node].position];
			[lines lineToPoint:nodes[i].position];
		}
	}
	[[NSColor colorWithWhite:0.7 alpha:1] setStroke];
	lines.lineWidth = 1 / scale;
	[lines stroke];
	for (NSUInteger i = 0; i < count; i++) {
		if (nodes[i].type != GSNodeTypeOffCurve || [handles containsIndex:i])
			[self drawKnobOfNode:nodes[i] selected:isSelected(i) scale:scale];
	}
}

// A knob as Glyphs draws them, whose own drawing only works in its tools:
// corners blue squares, smooth nodes green circles, handles small circles,
// white unless selected, in the view's points:
- (void)drawKnobOfNode:(GSNode *)node selected:(BOOL)selected
		scale:(double)scale {
	BOOL isHandle = node.type == GSNodeTypeOffCurve;
	BOOL isSmooth = node.connection != GSNodeConnectionSharp;
	CGFloat size = (isHandle ? 5 : 6.5) / scale;
	NSPoint point = node.position;
	NSRect rect = NSMakeRect(point.x - size / 2, point.y - size / 2, size, size);
	NSBezierPath *knob = isHandle || isSmooth
			? [NSBezierPath bezierPathWithOvalInRect:rect]
			: [NSBezierPath bezierPathWithRect:rect];
	NSColor *color = isHandle
			? [NSColor colorWithWhite:0.25 alpha:1]
			: isSmooth
				? [NSColor colorWithSRGBRed:0.3 green:0.69 blue:0.43 alpha:1]
				: [NSColor colorWithSRGBRed:0.29 green:0.48 blue:0.79 alpha:1];
	[(selected ? color : NSColor.whiteColor) setFill];
	[knob fill];
	[color setStroke];
	knob.lineWidth = 1 / scale;
	[knob stroke];
}

- (NSString *)trigger {
	return nil;
}

- (NSEventModifierFlags)tempTrigger {
	return 0;
}

- (BOOL)willSelectTempTool:(id)tempTool {
	return _dragLayer == nil;
}

#pragma mark - Events

- (GSLayer *)activeLayer {
	self.editViewController = [self.windowController activeEditViewController];
	return self.editViewController.graphicView.activeLayer;
}

- (NSPoint)locationOfEvent:(NSEvent *)event {
	return [self.editViewController.graphicView getActiveLocation:event];
}

- (void)handleMouse:(NSString *)type event:(NSEvent *)event {
	SGRuntime *runtime = [SGRuntime sharedRuntime];
	runtime.toolLayer = _dragLayer ?: [self activeLayer];
	[[self toolScript] handleMouse:type at:[self locationOfEvent:event]
			modifiers:event.modifierFlags];
	runtime.toolLayer = nil;
}

// Without a tool, the console's tool selects and moves as Glyphs' own do:
- (BOOL)hasScript {
	return [[self toolScript] hasTool];
}

- (void)mouseDown:(NSEvent *)event {
	if (![self hasScript]) {
		[super mouseDown:event];
		return;
	}
	GSLayer *layer = [self activeLayer];
	if (layer) {
		// Changes during the drag register no undo, see -mouseUp:
		_dragLayer = layer;
		_dragShapes = [[NSArray alloc] initWithArray:layer.shapes
				copyItems:YES];
		_dragEditCount = [SGRuntime sharedRuntime].editCount;
		[layer.undoManager disableUndoRegistration];
	}
	[self handleMouse:@"mousedown" event:event];
}

- (void)mouseDragged:(NSEvent *)event {
	if (_dragLayer) {
		[self handleMouse:@"mousemove" event:event];
	} else {
		[super mouseDragged:event];
	}
}

- (void)mouseUp:(NSEvent *)event {
	GSLayer *layer = _dragLayer;
	if (layer) {
		[self handleMouse:@"mouseup" event:event];
		NSUndoManager *undoManager = layer.undoManager;
		// Register the whole drag as one change of the layer's shapes, from
		// the ones before to the ones now:
		if ([SGRuntime sharedRuntime].editCount != _dragEditCount) {
			NSArray *shapes = [layer.shapes copy];
			layer.shapes = _dragShapes;
			[undoManager enableUndoRegistration];
			layer.shapes = shapes;
			[undoManager setActionName:self.title];
		} else {
			[undoManager enableUndoRegistration];
		}
		_dragLayer = nil;
		_dragShapes = nil;
	} else {
		[super mouseUp:event];
	}
}

- (void)mouseMoved:(NSEvent *)event {
	if ([self hasScript] && !_dragLayer) {
		[self handleMouse:@"mousemove" event:event];
	} else {
		[super mouseMoved:event];
	}
}

- (void)keyDown:(NSEvent *)event {
	if (![[self toolScript] handleKey:@"keydown" event:event])
		[super keyDown:event];
}

- (void)keyUp:(NSEvent *)event {
	if (![[self toolScript] handleKey:@"keyup" event:event])
		[super keyUp:event];
}

@end
