//
//  SGScriptFolders.h
//  Scriptographer for Glyphs
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

// A scripts folder at the top of the tree.
@interface SGFolder : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSURL *url;
// Hidden folders stay in the list, out of the tree:
@property (nonatomic) BOOL isVisible;
// The Examples: their scripts can't be changed, and nothing goes in them.
// They can only be hidden and moved.
@property (nonatomic) BOOL isSealed;
@end

// The folders of the tree, in its order, as VectorCraft's Script Folders
// keep them, and the dialog to change them.
@interface SGScriptFolders : NSObject

// All folders, also the hidden ones:
+ (NSArray<SGFolder *> *)load;
// Where scripts go by default, made on first use:
+ (NSURL *)myScriptsURL;
// Renames a folder in the list, not on disk, as the dialog does:
+ (void)setName:(NSString *)name ofFolderAtURL:(NSURL *)url;
// Script Folders, modal, which returns whether it changed the folders:
+ (BOOL)edit;

@end

NS_ASSUME_NONNULL_END
