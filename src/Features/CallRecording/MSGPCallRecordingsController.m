#import "MSGPCallRecordingsController.h"

#import "MSGPCallRecordingStore.h"
#import "MSGPAlert.h"
#import "MSGPToast.h"
#import "MSGPResources.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"

#import <AVFoundation/AVFoundation.h>
#import <LocalAuthentication/LocalAuthentication.h>

static NSString *const kCell = @"msgp.callrec.row";

@interface MSGPCallRecordingsController () <AVAudioPlayerDelegate>
@property (nonatomic, copy) NSArray<MSGPCallRecordingItem *> *items;
@property (nonatomic, strong, nullable) AVAudioPlayer *player;
@property (nonatomic, copy, nullable) NSString *playingFileName;
@property (nonatomic, strong, nullable) UIView *lockCover;
@property (nonatomic) BOOL unlocked;
@end

@implementation MSGPCallRecordingsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MSGPL(@"callrec.library.title");
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.tintColor = MSGPTintColor();
    self.tableView.backgroundColor = MSGPPanelColor();
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.08];
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:kCell];
    [self applyNavigationChrome];
    self.items = @[];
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
    if (MSGPEnabled(MSGPKeyCallRecFaceID) && !self.unlocked) {
        [self installLockCover];
        [self authenticate];
    } else {
        self.unlocked = YES;
        [self reload];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopPlayback];
}

#pragma mark - Face ID / passcode gate

- (void)installLockCover {
    if (self.lockCover) return;
    UIView *host = self.navigationController.view ?: self.view;
    UIView *cover = [[UIView alloc] initWithFrame:host.bounds];
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    cover.backgroundColor = MSGPPanelColor();

    UIImageView *glyph = [[UIImageView alloc] initWithImage:
        [UIImage msgp_symbolNamed:@"lock.fill" size:38 weight:UIImageSymbolWeightRegular]];
    glyph.tintColor = UIColor.secondaryLabelColor;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [cover addSubview:glyph];
    [NSLayoutConstraint activateConstraints:@[
        [glyph.centerXAnchor constraintEqualToAnchor:cover.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:cover.centerYAnchor],
    ]];
    [host addSubview:cover];
    self.lockCover = cover;
}

- (void)authenticate {
    LAContext *context = [[LAContext alloc] init];
    LAPolicy policy = LAPolicyDeviceOwnerAuthentication;   // biometry, then passcode
    NSError *error = nil;
    if (![context canEvaluatePolicy:policy error:&error]) {
        // No passcode set means the device cannot lock anything; opening is the
        // only sensible choice rather than trapping the user out of their files.
        [self unlock];
        return;
    }
    __weak __typeof(self) weakSelf = self;
    [context evaluatePolicy:policy localizedReason:MSGPL(@"callrec.library.unlock")
                      reply:^(BOOL success, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (success) [weakSelf unlock];
            else [weakSelf.navigationController popViewControllerAnimated:YES];
        });
    }];
}

- (void)unlock {
    self.unlocked = YES;
    [self.lockCover removeFromSuperview];
    self.lockCover = nil;
    [self reload];
}

#pragma mark - Data

- (void)reload {
    self.items = [MSGPCallRecordingStore.shared allRecordings];
    [self updateEmptyState];
    [self.tableView reloadData];
}

- (void)updateEmptyState {
    if (self.items.count > 0) { self.tableView.backgroundView = nil; return; }
    UILabel *empty = [[UILabel alloc] init];
    empty.text = MSGPL(@"callrec.library.empty");
    empty.textColor = UIColor.secondaryLabelColor;
    empty.font = MSGPFont(15, UIFontWeightRegular);
    empty.textAlignment = NSTextAlignmentCenter;
    empty.numberOfLines = 0;
    self.tableView.backgroundView = empty;
}

- (NSString *)detailForItem:(MSGPCallRecordingItem *)item {
    static NSDateFormatter *date;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        date = [[NSDateFormatter alloc] init];
        date.dateStyle = NSDateFormatterMediumStyle;
        date.timeStyle = NSDateFormatterShortStyle;
    });
    NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)item.sizeBytes
                                                    countStyle:NSByteCountFormatterCountStyleFile];
    NSString *length = [NSString stringWithFormat:@"%ld:%02ld",
                        (long)item.duration / 60, (long)item.duration % 60];
    return [NSString stringWithFormat:@"%@  ·  %@  ·  %@", [date stringFromDate:item.date], length, size];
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
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    MSGPCallRecordingItem *item = self.items[indexPath.row];

    cell.textLabel.text = item.displayName;
    cell.textLabel.font = MSGPFont(16, UIFontWeightMedium);
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.text = [self detailForItem:item];
    cell.detailTextLabel.font = MSGPFont(12, UIFontWeightRegular);
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;

    // A pinned recording carries the pin glyph on the trailing edge; it is the
    // one that storage-cap eviction never touches.
    if (item.pinned) {
        UIImageView *badge = [[UIImageView alloc] initWithImage:
            [UIImage msgp_symbolNamed:@"pin.fill" size:14 weight:UIImageSymbolWeightRegular]];
        badge.tintColor = UIColor.secondaryLabelColor;
        cell.accessoryView = badge;
    } else {
        cell.accessoryView = nil;
    }

    BOOL playing = [self.playingFileName isEqualToString:item.fileName];
    cell.imageView.image = [UIImage msgp_symbolNamed:(playing ? @"pause.circle.fill" : @"play.circle.fill")
                                                size:26 weight:UIImageSymbolWeightRegular];
    cell.imageView.tintColor = MSGPTintColor();
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self togglePlaybackForItem:self.items[indexPath.row]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSGPCallRecordingItem *item = self.items[indexPath.row];
    __weak __typeof(self) weakSelf = self;

    UIContextualAction *del = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:MSGPL(@"callrec.action.delete")
                          handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [weakSelf confirmDelete:item];
        done(YES);
    }];
    UIContextualAction *rename = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:MSGPL(@"callrec.action.rename")
                          handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [weakSelf promptRename:item];
        done(YES);
    }];
    rename.backgroundColor = UIColor.systemGrayColor;
    return [UISwipeActionsConfiguration configurationWithActions:@[del, rename]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSGPCallRecordingItem *item = self.items[indexPath.row];
    __weak __typeof(self) weakSelf = self;
    UIContextualAction *pin = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
                            title:item.pinned ? MSGPL(@"callrec.action.unpin") : MSGPL(@"callrec.action.pin")
                          handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        [MSGPCallRecordingStore.shared setPinned:!item.pinned forRecording:item];
        [weakSelf reload];
        done(YES);
    }];
    pin.backgroundColor = MSGPTintColor();
    return [UISwipeActionsConfiguration configurationWithActions:@[pin]];
}

#pragma mark - Rename / delete

- (void)promptRename:(MSGPCallRecordingItem *)item {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:MSGPL(@"callrec.action.rename")
                         message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = item.displayName;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak __typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:MSGPL(@"common.cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:MSGPL(@"callrec.action.save")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        [MSGPCallRecordingStore.shared renameRecording:item to:alert.textFields.firstObject.text];
        [weakSelf reload];
    }]];
    alert.view.tintColor = UIColor.systemBlueColor;
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmDelete:(MSGPCallRecordingItem *)item {
    __weak __typeof(self) weakSelf = self;
    [MSGPAlert showWithTitle:MSGPL(@"callrec.delete.title")
                     message:MSGPL(@"callrec.delete.message")
                 cancelTitle:MSGPL(@"common.cancel")
                confirmTitle:MSGPL(@"callrec.action.delete")
                 destructive:YES
                   onConfirm:^{
        if ([weakSelf.playingFileName isEqualToString:item.fileName]) [weakSelf stopPlayback];
        [MSGPCallRecordingStore.shared deleteRecording:item];
        [weakSelf reload];
    }
                    onCancel:nil];
}

#pragma mark - Playback

- (void)togglePlaybackForItem:(MSGPCallRecordingItem *)item {
    if ([self.playingFileName isEqualToString:item.fileName]) {
        [self stopPlayback];
        return;
    }
    [self stopPlayback];

    NSError *error = nil;
    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
    [AVAudioSession.sharedInstance setActive:YES error:nil];
    self.player = [[AVAudioPlayer alloc] initWithContentsOfURL:item.fileURL error:&error];
    if (!self.player) {
        [MSGPToastManager.shared showMessage:MSGPL(@"callrec.play.failed") success:NO];
        return;
    }
    self.player.delegate = self;
    [self.player play];
    self.playingFileName = item.fileName;
    [self.tableView reloadData];
}

- (void)stopPlayback {
    [self.player stop];
    self.player = nil;
    if (self.playingFileName) {
        self.playingFileName = nil;
        [self.tableView reloadData];
    }
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    [self stopPlayback];
}

@end
