//
//  SGWindowController.h
//  Scriptographer for Glyphs
//

#import "SGPanelController.h"

NS_ASSUME_NONNULL_BEGIN

// The Scriptographer panel, as VectorCraft's: the scripts folders as a tree
// (the Examples, sealed, My Scripts, and the folders the user adds), and the
// buttons to run, stop, edit and make scripts, and to show the console, and a
// menu for what's right-clicked.
@interface SGWindowController : SGPanelController

+ (void)addMenuItem;
// Runs the `__init__` scripts of the folders, as Glyphs starts:
+ (void)runInitScripts;
+ (instancetype)sharedController;

@end

NS_ASSUME_NONNULL_END
