#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The base of mdPreview's document class. It adds no behaviour; it only declares, for Swift, the
/// isolation `-init` really has.
///
/// The SDK marks `NSDocument` main-actor isolated, `-init` included. But a document class that
/// returns YES from `+canConcurrentlyReadDocumentsOfType:` is made by `NSDocumentController` on a
/// background thread: `-initWithContentsOfURL:ofType:error:` runs there and calls `-init`. Swift
/// always emits an override of the inherited `-init` for a Swift subclass, isolated like the class,
/// and that override checks for the main actor at run time and traps on the background thread.
@interface MDPDocumentBase : NSDocument

/// Shown to trap: launching the app with a file crashed in `@objc MarkdownDocument.init()` on
/// NSDocumentController's background queue until this was declared non-isolated.
- (instancetype)init NS_DESIGNATED_INITIALIZER NS_SWIFT_NONISOLATED;

/// `NSDocument`'s own property, declared again only to say it is non-isolated: AppKit reads it on
/// the background thread it makes a concurrently read document on, so a Swift override isolated
/// to the main actor traps there (`MarkdownDocument.displayName`, which neutralises the name).
@property (copy, null_resettable) NSString *displayName NS_SWIFT_NONISOLATED;

@end

NS_ASSUME_NONNULL_END
