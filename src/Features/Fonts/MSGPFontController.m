// See MSGPFontController.h.

#import "MSGPFontController.h"

#import "MSGPFontManager.h"
#import "MSGPResources.h"
#import "MSGPToast.h"
#import "MSGPlus.h"

static NSString *const kCell = @"msgp.font.row";

typedef NS_ENUM(NSInteger, MSGPFontSection) {
    MSGPFontSectionSystem = 0,   // Messenger's own face
    MSGPFontSectionBundled,
    MSGPFontSectionImported,
    MSGPFontSectionImport,       // the "Import" action row
    MSGPFontSectionCount,
};

@interface MSGPFontController () <UIDocumentPickerDelegate>
@property (nonatomic, copy) NSArray<NSDictionary *> *bundled;
@property (nonatomic, copy) NSArray<NSDictionary *> *imported;
@end

@implementation MSGPFontController

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _bundled = [MSGPFontManager.shared bundledFonts];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MSGPL(@"row.customfont.title");
    self.imported = [MSGPFontManager.shared importedFonts];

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

#pragma mark Model

- (NSString *)psNameForSection:(NSInteger)section row:(NSInteger)row {
    if (section == MSGPFontSectionBundled) return self.bundled[row][MSGPFontPSNameKey];
    if (section == MSGPFontSectionImported) return self.imported[row][MSGPFontPSNameKey];
    return nil;   // system
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return MSGPFontSectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case MSGPFontSectionSystem:   return 1;
        case MSGPFontSectionBundled:  return (NSInteger)self.bundled.count;
        case MSGPFontSectionImported: return (NSInteger)self.imported.count;
        case MSGPFontSectionImport:   return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == MSGPFontSectionBundled) return MSGPL(@"customfont.section.bundled");
    if (section == MSGPFontSectionImported && self.imported.count) return MSGPL(@"customfont.section.imported");
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kCell forIndexPath:indexPath];
    cell.backgroundColor = MSGPCardColor();
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.textLabel.textColor = UIColor.labelColor;

    if (indexPath.section == MSGPFontSectionImport) {
        cell.textLabel.text = MSGPL(@"customfont.import");
        cell.textLabel.textColor = MSGPTintColor();
        cell.textLabel.font = MSGPFont(16, UIFontWeightMedium);
        return cell;
    }

    NSString *ps = [self psNameForSection:indexPath.section row:indexPath.row];
    NSString *display;
    if (indexPath.section == MSGPFontSectionSystem) {
        display = MSGPL(@"customfont.system");
        cell.textLabel.font = MSGPFont(16, UIFontWeightRegular);
    } else {
        NSArray<NSDictionary *> *source = indexPath.section == MSGPFontSectionBundled ? self.bundled : self.imported;
        display = source[indexPath.row][MSGPFontDisplayKey];
        // Rendered in its own face, so the row is its own preview.
        cell.textLabel.font = [MSGPFontManager.shared rawFontWithName:ps size:18] ?: MSGPFont(16, UIFontWeightRegular);
    }
    cell.textLabel.text = display;

    NSString *active = [MSGPFontManager.shared activePSName];
    BOOL selected = (ps == nil) ? (active == nil) : [ps isEqualToString:active];
    if (selected) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == MSGPFontSectionImport) {
        [self presentImportPicker];
        return;
    }
    [MSGPFontManager.shared setActivePSName:[self psNameForSection:indexPath.section row:indexPath.row]];
    [tableView reloadData];
}

// Only imported faces can be removed.
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != MSGPFontSectionImported) return nil;
    NSString *ps = self.imported[indexPath.row][MSGPFontPSNameKey];
    __weak __typeof(self) weakSelf = self;
    UIContextualAction *delete =
        [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                title:MSGPL(@"common.delete")
                                              handler:^(UIContextualAction *action, UIView *view,
                                                        void (^done)(BOOL)) {
        [MSGPFontManager.shared deleteImportedFontWithPSName:ps];
        weakSelf.imported = [MSGPFontManager.shared importedFonts];
        [weakSelf.tableView reloadData];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[ delete ]];
}

#pragma mark Import

- (void)presentImportPicker {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initWithDocumentTypes:@[ @"public.truetype-ttf-font", @"public.opentype-font",
                                 @"public.truetype-font", @"public.font" ]
                       inMode:UIDocumentPickerModeImport];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    NSString *err = nil;
    NSDictionary *entry = [MSGPFontManager.shared importFontAtURL:url error:&err];
    if (!entry) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.fontImportFailed") success:NO];
        return;
    }
    self.imported = [MSGPFontManager.shared importedFonts];
    [MSGPFontManager.shared setActivePSName:entry[MSGPFontPSNameKey]];
    [self.tableView reloadData];
    [MSGPToastManager.shared showMessage:MSGPL(@"toast.fontImported") success:YES];
}

@end
