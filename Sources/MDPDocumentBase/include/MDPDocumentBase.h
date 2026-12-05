#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The base of mdPreview's document class. It adds no behaviour; it only declares, for Swift, the
/// isolation some `NSDocument` members really have.
///
/// The SDK marks `NSDocument` main-actor isolated, and marks only some members non-isolated. But a
/// document class that returns YES from `+canConcurrentlyReadDocumentsOfType:` is made and read by
/// `NSDocumentController` on a background thread: `-initWithContentsOfURL:ofType:error:` runs
/// there, calling `-init`, `-readFromURL:ofType:error:` and `-setFileURL:`, which in turn reads
/// `+preservesVersions` and other class settings. A Swift override of a member the SDK calls
/// main-actor isolated checks for the main actor at run time and traps on that thread. Declaring
/// those members non-isolated here lets the Swift subclass override them as non-isolated. Every
/// such override in the subclass must be safe on any thread.
@interface MDPDocumentBase : NSDocument

- (instancetype)init NS_DESIGNATED_INITIALIZER NS_SWIFT_NONISOLATED;

+ (BOOL)canConcurrentlyReadDocumentsOfType:(NSString *)typeName NS_SWIFT_NONISOLATED;
@property (class, readonly) BOOL preservesVersions NS_SWIFT_NONISOLATED;
@property (class, readonly) BOOL autosavesDrafts NS_SWIFT_NONISOLATED;
@property (class, readonly) BOOL usesUbiquitousStorage NS_SWIFT_NONISOLATED;

@property (getter=isDocumentEdited, readonly) BOOL documentEdited NS_SWIFT_NONISOLATED;
@property (readonly) BOOL hasUnautosavedChanges NS_SWIFT_NONISOLATED;
@property BOOL hasUndoManager NS_SWIFT_NONISOLATED;
@property (nullable, strong) NSUndoManager *undoManager NS_SWIFT_NONISOLATED;
- (void)updateChangeCount:(NSDocumentChangeType)change NS_SWIFT_NONISOLATED;
- (void)updateChangeCountWithToken:(id)changeCountToken forSaveOperation:(NSSaveOperationType)saveOperation NS_SWIFT_NONISOLATED;
- (void)scheduleAutosaving NS_SWIFT_NONISOLATED;

@end

NS_ASSUME_NONNULL_END
