#import "MDPDocumentBase.h"

@implementation MDPDocumentBase

// The properties are only redeclared: NSDocument implements them, so nothing is synthesised here.
@dynamic documentEdited, hasUnautosavedChanges, hasUndoManager, undoManager;

- (instancetype)init {
    return [super init];
}

+ (BOOL)canConcurrentlyReadDocumentsOfType:(NSString *)typeName {
    return [super canConcurrentlyReadDocumentsOfType:typeName];
}

+ (BOOL)preservesVersions {
    return [super preservesVersions];
}

+ (BOOL)autosavesDrafts {
    return [super autosavesDrafts];
}

+ (BOOL)usesUbiquitousStorage {
    return [super usesUbiquitousStorage];
}

- (void)updateChangeCount:(NSDocumentChangeType)change {
    [super updateChangeCount:change];
}

- (void)updateChangeCountWithToken:(id)changeCountToken forSaveOperation:(NSSaveOperationType)saveOperation {
    [super updateChangeCountWithToken:changeCountToken forSaveOperation:saveOperation];
}

- (void)scheduleAutosaving {
    [super scheduleAutosaving];
}

@end
