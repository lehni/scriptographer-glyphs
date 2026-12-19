//
//  SGScriptTool.h
//  Scriptographer for Glyphs
//

#import <GlyphsApp/GlyphsApp.h>

@class SGScript;

NS_ASSUME_NONNULL_BEGIN

// A tool in Glyphs' toolbar that hands its mouse and key events to its
// script: the Script tool itself to the console, and each running tool script
// a button of its own, a subclass made for the script. Loading it also adds
// Scriptographer to the sidebar and the Window menu.
@interface SGScriptTool : GlyphsPathPlugin

// Adds buttons for the scripts that made tools, selecting the newest in the
// current window, and removes those of scripts that stopped:
+ (void)updateButtons;
// The script of the tool selected in the current window:
+ (nullable SGScript *)activeScript;

@end

NS_ASSUME_NONNULL_END
