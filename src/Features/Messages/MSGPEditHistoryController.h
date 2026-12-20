// A half-sheet showing a message's versions on a timeline, each diffed against
// the one before it (added words highlighted, removed words struck through).

#import <UIKit/UIKit.h>
#import "MSGPMessageMemory.h"

@interface MSGPEditHistoryController : UIViewController
+ (void)presentForVersions:(NSArray<MSGPEditEntry *> *)versions;
@end
