#import "MDPDocumentBase.h"

@implementation MDPDocumentBase

// NSDocument's accessors; the header only restates the property's isolation.
@dynamic displayName;

- (instancetype)init {
    return [super init];
}

@end
