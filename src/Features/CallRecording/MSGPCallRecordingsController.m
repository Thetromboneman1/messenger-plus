#import "MSGPCallRecordingsController.h"

#import "MSGPCallRecordingFiles.h"
#import "MSGPAlert.h"
#import "MSGPToast.h"
#import "MSGPResources.h"
#import "MSGPlus.h"

#import <AVFoundation/AVFoundation.h>

static NSString *const kCell = @"msgp.callrec.row";

@interface MSGPCallRecordingsController () <AVAudioPlayerDelegate>
@property (nonatomic, copy) NSArray<NSURL *> *items;
@property (nonatomic, strong, nullable) AVAudioPlayer *player;
@property (nonatomic, copy, nullable) NSString *playingName;
@end

@implementation MSGPCallRecordingsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MSGPL(@"callrec.list.title");
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.tintColor = MSGPTintColor();
    self.tableView.backgroundColor = MSGPPanelColor();
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.08];
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:kCell];
    [self applyNavigationChrome];
}

- (void)applyNavigationChrome {
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (!bar) return;
    self.navigationController.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    bar.tintColor = MSGPTintColor();
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = MSGPPanelColor();
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName : MSGPIconColor(),
        NSFontAttributeName : MSGPFont(17, UIFontWeightSemibold),
    };
    bar.standardAppearance = appearance;
    bar.scrollEdgeAppearance = appearance;
    bar.compactAppearance = appearance;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopPlayback];
}

- (void)reload {
    NSURL *folder = MSGPRecordingsFolder(@"audio");
    NSArray<NSURL *> *contents = folder ? [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:folder
      includingPropertiesForKeys:@[NSURLCreationDateKey, NSURLFileSizeKey]
                         options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] : @[];
    self.items = [contents sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        NSDate *da = nil, *db = nil;
        [a getResourceValue:&da forKey:NSURLCreationDateKey error:nil];
        [b getResourceValue:&db forKey:NSURLCreationDateKey error:nil];
        return [db compare:da ?: NSDate.distantPast];
    }];
    [self updateEmptyState];
    [self.tableView reloadData];
}

- (void)updateEmptyState {
    if (self.items.count > 0) { self.tableView.backgroundView = nil; return; }
    UILabel *empty = [[UILabel alloc] init];
    empty.text = MSGPL(@"callrec.list.empty");
    empty.textColor = UIColor.secondaryLabelColor;
    empty.font = MSGPFont(15, UIFontWeightRegular);
    empty.textAlignment = NSTextAlignmentCenter;
    empty.numberOfLines = 0;
    self.tableView.backgroundView = empty;
}

- (NSString *)detailFor:(NSURL *)url {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil];
    static NSDateFormatter *date;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        date = [[NSDateFormatter alloc] init];
        date.dateStyle = NSDateFormatterMediumStyle;
        date.timeStyle = NSDateFormatterShortStyle;
    });
    NSString *when = [date stringFromDate:attrs[NSFileCreationDate] ?: NSDate.date];
    NSString *size = [NSByteCountFormatter stringFromByteCount:[attrs[NSFileSize] longLongValue]
                                                    countStyle:NSByteCountFormatterCountStyleFile];
    return [NSString stringWithFormat:@"%@  ·  %@", when, size];
}

#pragma mark - Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kCell];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:kCell];
    }
    cell.backgroundColor = MSGPCardColor();
    NSURL *url = self.items[indexPath.row];
    cell.textLabel.text = url.lastPathComponent.stringByDeletingPathExtension;
    cell.textLabel.font = MSGPFont(16, UIFontWeightMedium);
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.text = [self detailFor:url];
    cell.detailTextLabel.font = MSGPFont(12, UIFontWeightRegular);
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;

    BOOL playing = [self.playingName isEqualToString:url.lastPathComponent];
    cell.imageView.image = [UIImage msgp_symbolNamed:(playing ? @"pause.circle.fill" : @"play.circle.fill")
                                                size:26 weight:UIImageSymbolWeightRegular];
    cell.imageView.tintColor = MSGPTintColor();
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self togglePlay:self.items[indexPath.row]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSURL *url = self.items[indexPath.row];
    __weak __typeof(self) weakSelf = self;

    UIContextualAction *del = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:MSGPL(@"callrec.action.delete")
                          handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [weakSelf confirmDelete:url];
        done(YES);
    }];
    UIContextualAction *save = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:MSGPL(@"callrec.action.save")
                          handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [weakSelf exportToFiles:url];
        done(YES);
    }];
    save.backgroundColor = MSGPTintColor();
    return [UISwipeActionsConfiguration configurationWithActions:@[del, save]];
}

#pragma mark - Export / delete

- (void)exportToFiles:(NSURL *)url {
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) {
        [MSGPToastManager.shared showMessage:MSGPL(@"callrec.export.failed") success:NO];
        return;
    }
    // The system presents its own Files destination picker and does the copy; no
    // bookmark or scope is involved.
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForExportingURLs:@[url] asCopy:YES];
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)confirmDelete:(NSURL *)url {
    __weak __typeof(self) weakSelf = self;
    [MSGPAlert showWithTitle:MSGPL(@"callrec.delete.title")
                     message:MSGPL(@"callrec.delete.message")
                 cancelTitle:MSGPL(@"common.cancel")
                confirmTitle:MSGPL(@"callrec.action.delete")
                 destructive:YES
                   onConfirm:^{
        if ([weakSelf.playingName isEqualToString:url.lastPathComponent]) [weakSelf stopPlayback];
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        [weakSelf reload];
    }
                    onCancel:nil];
}

#pragma mark - Playback

- (void)togglePlay:(NSURL *)url {
    if ([self.playingName isEqualToString:url.lastPathComponent]) { [self stopPlayback]; return; }
    [self stopPlayback];

    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
    [AVAudioSession.sharedInstance setActive:YES error:nil];
    self.player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil];
    if (!self.player) {
        [MSGPToastManager.shared showMessage:MSGPL(@"callrec.play.failed") success:NO];
        return;
    }
    self.player.delegate = self;
    [self.player play];
    self.playingName = url.lastPathComponent;
    [self.tableView reloadData];
}

- (void)stopPlayback {
    [self.player stop];
    self.player = nil;
    if (self.playingName) {
        self.playingName = nil;
        [self.tableView reloadData];
    }
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    [self stopPlayback];
}

@end
