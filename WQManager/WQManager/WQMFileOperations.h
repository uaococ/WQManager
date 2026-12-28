//
//  WQMFileOperations.h
//  WQManager
//
//  Copy / move / rename / new-folder for the container browser, modelled on
//  WQ Files' staged copy (kolbicz/WQFiles, GPL-3.0): an item is copied into a
//  staging folder inside the destination first and only then swapped into
//  place, so a failed copy never destroys what was already there, and a move
//  deletes the source only after the copy has landed. The pasteboard holds
//  a borrowed sandbox grant on each staged item's folder from Copy/Cut until
//  the paste lands or the staging is cleared, so leaving the source folder
//  cannot lose access to the source before Paste runs.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WQMFileConflictPolicy) {
    WQMFileConflictReplace = 0,   // swap the staged copy over the existing item
    WQMFileConflictSkip,          // leave both alone
    WQMFileConflictKeepBoth,      // land beside it as "name 2", "name 3", …
};

/// What the user staged with Copy or Cut, waiting for a Paste somewhere.
@interface WQMFilePasteboard : NSObject
@property (class, nonatomic, readonly) WQMFilePasteboard *shared;
@property (nonatomic, copy, readonly) NSArray<NSString *> *paths;
@property (nonatomic, readonly) BOOL isMove;
@property (nonatomic, readonly) BOOL hasItems;
- (void)stagePaths:(NSArray<NSString *> *)paths move:(BOOL)move;
- (void)clear;
@end

@interface WQMFileOperations : NSObject

/// A name the user typed for rename / new folder: non-empty, no slash, not
/// "." or "..". Returns the trimmed name, or nil when it is not usable.
+ (nullable NSString *)validName:(NSString *)name;

/// YES when any item would land on an existing name in destinationDirectory.
+ (BOOL)hasConflictForPaths:(NSArray<NSString *> *)paths
        inDirectory:(NSString *)destinationDirectory;

/// Copies (move=NO) or moves (move=YES) every path into destinationDirectory.
/// Returns the number of items that landed; *skipped counts conflict-skips and
/// no-ops, *errorText the first failure. A move removes the source only after
/// its copy is in place (or renames in place when that is possible), so a
/// failure never loses the source. An item whose copy landed but whose
/// source (move) or replaced predecessor could not be removed counts as
/// landed and still sets *errorText: it is a partial success, and treating
/// it as a failure would make a retry duplicate it.
+ (NSUInteger)transferPaths:(NSArray<NSString *> *)paths
                toDirectory:(NSString *)destinationDirectory
                       move:(BOOL)move
                     policy:(WQMFileConflictPolicy)policy
                    skipped:(NSUInteger *_Nullable)skipped
                      error:(NSString *_Nullable *_Nullable)errorText;

/// Renames one item in place. Refuses when the new name is taken.
+ (BOOL)renamePath:(NSString *)path
            toName:(NSString *)name
             error:(NSString *_Nullable *_Nullable)errorText;

/// Creates a folder inside directory. Refuses when the name is taken.
+ (BOOL)createFolderNamed:(NSString *)name
              inDirectory:(NSString *)directory
                    error:(NSString *_Nullable *_Nullable)errorText;

@end

NS_ASSUME_NONNULL_END
