// Settings UI.
//
// A top-level menu of categories (each a row with a monochrome glyph, a title
// and a short summary) plus an info card (developer, links, versions). Tapping a
// category pushes a page holding only that category's switches: the iOS Settings
// pattern, short per screen rather than one long mixed list.
//
// The whole panel uses a fixed dark palette (MSGPPanelColor / MSGPCardColor),
// pinned regardless of the host app's dark / light setting.
//
// The category catalog is empty: this is the skeleton, and a feature adds its
// own category (or a row in an existing one) as it is added. The machinery below
// (the cell, the table base class, the row builders, the detail page) is
// complete and unchanged, so a feature only ever edits MSGPCategoryCatalog().
// .agents/features/settings-ui.md has the shipped catalog row-for-row.

#import "MSGPSettingsController.h"
#import "MSGPSearchBar.h"
#import "MSGPAppIconController.h"
#import "MSGPFontController.h"
#import "MSGPFontManager.h"
#import "MSGPCacheCleaner.h"
#import "MSGPLanguageController.h"
#import "MSGPUpdateChecker.h"
#import "MSGPWelcomeController.h"
#import "MSGPPrefs.h"
#import "MSGPResources.h"
#import "MSGPAlert.h"
#import "MSGPSheet.h"
#import "MSGPToast.h"
#import "MSGPCallRecordingFiles.h"
#import "MSGPMessageMemory.h"
#import "MSGPNotifyDiagnostics.h"
#import "MSGPTrace.h"
#import <objc/runtime.h>
#import <Photos/Photos.h>

// The tweak's version is injected from the control file at build time
// (-DMSGP_VERSION in the Makefile), so it is never hardcoded here.
#ifndef MSGP_VERSION
#define MSGP_VERSION @"-"
#endif

#pragma mark - Row / section model keys

static NSString *const kRowType     = @"type";
static NSString *const kRowKey      = @"key";      // pref key, action id, or link URL
static NSString *const kRowTitle    = @"title";
static NSString *const kRowDesc     = @"desc";
static NSString *const kRowIcon     = @"icon";
static NSString *const kRowValue    = @"value";    // trailing value text (info / action)
static NSString *const kRowLink     = @"link";     // tappable URL (info rows)
static NSString *const kRowDanger   = @"danger";
static NSString *const kRowIconTint = @"iconTint";  // overrides the shared icon colour
static NSString *const kRowGlyph    = @"glyph";     // replaces the push chevron
static NSString *const kRowCategory = @"category"; // detail sections for a menu row
static NSString *const kRowConfirm  = @"confirmOnEnable"; // {title,message,confirm} alert before a switch turns on
static NSString *const kRowDisabled = @"disabled";   // shown muted, and not tappable
static NSString *const kRowOwner    = @"owner";      // category a search result came from

static NSString *const kTypeSwitch   = @"switch";
static NSString *const kTypeAction   = @"action";
static NSString *const kTypeInfo     = @"info";
static NSString *const kTypeCategory = @"catnav";

static NSString *const kSecRows   = @"rows";
static NSString *const kSecFooter = @"footer";

static NSString *const kActionReset   = @"reset";
static NSString *const kActionSuspend = @"suspend";
static NSString *const kActionAppIcon = @"appIcon";
static NSString *const kActionLanguage   = @"language";
static NSString *const kActionClearCache = @"clearCache";
static NSString *const kActionCacheSchedule = @"cacheSchedule";
static NSString *const kActionTabBarStyle   = @"tabBarStyle";
static NSString *const kActionCustomFont    = @"customFont";
static NSString *const kActionFontScale     = @"fontScale";
static NSString *const kActionWelcome    = @"welcome";
static NSString *const kActionCheckUpdate = @"checkUpdate";
static NSString *const kActionLogExport  = @"logExport";
static NSString *const kActionLogClear   = @"logClear";
static NSString *const kActionCallRecPhotos = @"callRecPhotos";
static NSString *const kActionNotifyExport  = @"notifyExport";
static NSString *const kActionHistoryExport = @"historyExport";
static NSString *const kActionHistoryImport = @"historyImport";
static NSString *const kActionHistoryClear  = @"historyClear";

/// Associated-object key for a switch's confirm-on-enable payload.
static const void *kMSGPSwitchConfirmKey = &kMSGPSwitchConfirmKey;

/// YES for a switch whose state changes how another row in the same page reads,
/// so the page has to be rebuilt rather than just the preference written.
static BOOL MSGPRowGatesOtherRows(NSString *key);

static NSString *const kCellIdentifier = @"msgp.settings.row";
static NSString *const kTelegramURL    = @"https://t.me/ReFacebookPlus";
static NSString *const kGitHubOwner    = @"shajon-dev";
static NSString *const kGitHubURL      = @"https://github.com/shajon-dev/Messenger-Plus";

// The row follows contentView's own layout margins, the guide system cells lay
// out against, so it tracks whatever inset UIKit draws the card with. This is
// the hard floor for when those margins come back at zero.
static const CGFloat kContentFloor = 12.0;

#pragma mark - Icon loading

/// Monochrome bundled glyph / SF Symbol by default; the app logo is rendered in
/// its own colours instead of flattened to white.
static UIImage *MSGPSettingsIcon(NSString *name) {
    static NSSet *original;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ original = [NSSet setWithArray:@[@"logo", @"telegram"]]; });

    // The host app's own icon, as it stands on the home screen.
    if ([name isEqualToString:@"messenger"]) {
        NSArray *files = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
        UIImage *icon = [UIImage imageNamed:files.lastObject ?: @"AppIcon60x60"];
        CGRect rect = CGRectMake(0, 0, 20, 20);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:rect.size];
        return [[renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:4.5] addClip];
            [icon drawInRect:rect];
        }] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    if ([original containsObject:name]) {
        UIImage *img = [UIImage imageNamed:name
                                  inBundle:NSBundle.msgp_resourceBundle
             compatibleWithTraitCollection:nil];
        return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    UIImage *img = [UIImage msgp_imageNamed:name];
    if (!img) img = [UIImage msgp_symbolNamed:name size:20 weight:UIImageSymbolWeightRegular];
    return img;
}

/// Redrawn at a given point size: a bundle glyph carries its own, and a bar
/// item shows an image whatever size it arrives at.
static UIImage *MSGPScaledIcon(UIImage *image, CGFloat side) {
    if (!image) return nil;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *scaled = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, side, side)];
    }];
    return [scaled imageWithRenderingMode:image.renderingMode];
}

#pragma mark - Cell

@interface MSGPSettingsCell : UITableViewCell
@property (nonatomic, strong) UIView *iconTile;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *descLabel;
@property (nonatomic, strong) UIStackView *labelStack;
@property (nonatomic, strong) UIView *accessoryContainer;
@end

@implementation MSGPSettingsCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = MSGPCardColor();
        self.clipsToBounds = YES;
        self.contentView.clipsToBounds = NO;

        UIView *selected = [[UIView alloc] init];
        selected.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
        self.selectedBackgroundView = selected;

        // Invisible slot that keeps the glyph aligned and the label indent
        // consistent; the glyph is monochrome, with no coloured tile.
        _iconTile = [[UIView alloc] init];
        _iconTile.backgroundColor = UIColor.clearColor;
        _iconTile.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_iconTile];

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = MSGPIconColor();
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [_iconTile addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = MSGPFont(16, UIFontWeightRegular);
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _titleLabel.allowsDefaultTighteningForTruncation = YES;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                       forAxis:UILayoutConstraintAxisHorizontal];

        _descLabel = [[UILabel alloc] init];
        _descLabel.font = MSGPFont(12, UIFontWeightRegular);
        _descLabel.textColor = UIColor.secondaryLabelColor;
        _descLabel.numberOfLines = 0;
        _descLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [_descLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisHorizontal];
        [_descLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisHorizontal];

        _labelStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _descLabel]];
        _labelStack.axis = UILayoutConstraintAxisVertical;
        _labelStack.alignment = UIStackViewAlignmentLeading;
        _labelStack.spacing = 1.5;
        _labelStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_labelStack];

        _accessoryContainer = [[UIView alloc] init];
        _accessoryContainer.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_accessoryContainer];

        [_labelStack setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_accessoryContainer setContentHuggingPriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];
        [_accessoryContainer setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                             forAxis:UILayoutConstraintAxisHorizontal];

        NSLayoutConstraint *centerY = [_labelStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor];
        centerY.priority = UILayoutPriorityDefaultHigh;

        NSLayoutConstraint *cvWidth = [self.contentView.widthAnchor constraintEqualToAnchor:self.widthAnchor];
        cvWidth.priority = UILayoutPriorityDefaultHigh;

        // Equal distances on both sides, from the same guide, so the icon and the
        // switch are always the same distance from the border as each other.
        // Breakable, so the floor below wins if the margins are ever zero.
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        NSLayoutConstraint *iconLeadingToMargin =
            [_iconTile.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor];
        NSLayoutConstraint *accessoryTrailingToMargin =
            [_accessoryContainer.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor];
        iconLeadingToMargin.priority = UILayoutPriorityDefaultHigh;
        accessoryTrailingToMargin.priority = UILayoutPriorityDefaultHigh;

        [NSLayoutConstraint activateConstraints:@[
            cvWidth,

            iconLeadingToMargin,
            [_iconTile.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor
                                                                constant:kContentFloor],
            [_iconTile.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconTile.widthAnchor constraintEqualToConstant:29],
            [_iconTile.heightAnchor constraintEqualToConstant:29],

            [_iconView.centerXAnchor constraintEqualToAnchor:_iconTile.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconTile.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:22],
            [_iconView.heightAnchor constraintEqualToConstant:22],

            [_labelStack.leadingAnchor constraintEqualToAnchor:_iconTile.trailingAnchor constant:12],
            centerY,
            [_labelStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor
                                                               constant:9],
            [self.contentView.bottomAnchor constraintGreaterThanOrEqualToAnchor:_labelStack.bottomAnchor
                                                                       constant:9],
            [_labelStack.trailingAnchor constraintLessThanOrEqualToAnchor:_accessoryContainer.leadingAnchor
                                                                 constant:-10],

            accessoryTrailingToMargin,
            [_accessoryContainer.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor
                                                                        constant:-kContentFloor],
            [_accessoryContainer.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        ]];
    }
    return self;
}

- (void)layoutSubviews {
    CGFloat accessoryW = self.accessoryContainer.frame.size.width;
    if (accessoryW <= 0) accessoryW = 51.0;
    CGFloat textWidth = self.contentView.layoutMarginsGuide.layoutFrame.size.width
                        - 29 - 12 - 10 - accessoryW;
    if (textWidth > 0) {
        if (self.titleLabel.preferredMaxLayoutWidth != textWidth) {
            self.titleLabel.preferredMaxLayoutWidth = textWidth;
        }
        if (self.descLabel.preferredMaxLayoutWidth != textWidth) {
            self.descLabel.preferredMaxLayoutWidth = textWidth;
        }
    }
    [super layoutSubviews];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    for (UIView *subview in self.accessoryContainer.subviews) [subview removeFromSuperview];
    for (NSLayoutConstraint *c in self.accessoryContainer.constraints.copy) {
        [self.accessoryContainer removeConstraint:c];
    }
    self.titleLabel.text = nil;
    self.titleLabel.textColor = UIColor.labelColor;
    self.descLabel.text = nil;
    self.descLabel.hidden = YES;
    self.iconView.image = nil;
    self.iconView.tintColor = MSGPIconColor();
    self.selectionStyle = UITableViewCellSelectionStyleNone;
}

@end

#pragma mark - Base table controller

// Messenger swizzles -[UIBarButtonItem hidesSharedBackground] to answer YES for
// every item, opting its own bars out of the iOS 26 glass platter. A subclass
// method wins over the swizzled base one, so our bar items opt back in.
@interface MSGPBarButtonItem : UIBarButtonItem
/// YES drops the glass capsule iOS 26 puts behind a bar item.
@property (nonatomic) BOOL msgpPlain;
@end

// -viewIsAppearing: is an iOS 17 selector the typecheck SDK predates.
@interface UIViewController (MSGPViewIsAppearing)
- (void)viewIsAppearing:(BOOL)animated;
@end

@implementation MSGPBarButtonItem
- (BOOL)hidesSharedBackground { return self.msgpPlain; }
@end

@interface MSGPTableController : UITableViewController
/// Rebuilt rather than just redrawn: a row that reads a preference is built by
/// the catalog, so a plain -reloadData would redraw the stale row. The base
/// class has no catalog of its own, so this redraws; the detail page overrides
/// it to rebuild its sections first.
- (void)reloadCurrentCategory;
@end

@implementation MSGPTableController

- (void)reloadCurrentCategory {
    [self.tableView reloadData];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Pin a fixed dark appearance so the host app's theme can never shift it.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = MSGPPanelColor();
    self.view.tintColor = MSGPTintColor();

    // In a UITableViewController self.view *is* the table, so the panel colour has
    // to live on the table itself; a clear table let the cards show for a frame
    // over whatever was behind during a push/present, which read as the background
    // arriving late. A backgroundView keeps the surface solid through overscroll.
    self.tableView.backgroundColor = MSGPPanelColor();
    UIView *panelBackground = [[UIView alloc] init];
    panelBackground.backgroundColor = MSGPPanelColor();
    self.tableView.backgroundView = panelBackground;
    self.tableView.separatorInset = UIEdgeInsetsZero;
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.08];
    if (@available(iOS 15.0, *)) self.tableView.sectionHeaderTopPadding = 0;
    [self.tableView registerClass:MSGPSettingsCell.class forCellReuseIdentifier:kCellIdentifier];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56;

    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = MSGPPanelColor();
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName : UIColor.whiteColor,
        NSFontAttributeName : MSGPFont(20, UIFontWeightSemibold),
    };
    self.navigationController.navigationBar.standardAppearance = appearance;
    self.navigationController.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationController.navigationBar.compactAppearance = appearance;
    self.navigationController.navigationBar.tintColor = MSGPTintColor();
    // The back button a push shows is built from this item, so it is ours too.
    self.navigationItem.backBarButtonItem =
        [[MSGPBarButtonItem alloc] initWithTitle:@"" style:UIBarButtonItemStylePlain
                                          target:nil action:nil];

    // The repository sits opposite the back button on every page, so it is
    // reachable from wherever the user happens to be.
    // The artwork is 40pt square, which a bar item would show at its full size.
    UIImage *mark = [MSGPScaledIcon(MSGPSettingsIcon(@"github"), 22)
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    MSGPBarButtonItem *repository =
        [[MSGPBarButtonItem alloc] initWithImage:mark style:UIBarButtonItemStylePlain
                                          target:self action:@selector(openRepository)];
    // The glyph is a disc with the mark cut out of it, so the icon colour paints
    // the disc, the way the about card carries it.
    repository.tintColor = MSGPIconColor();
    repository.msgpPlain = YES;
    self.navigationItem.rightBarButtonItem = repository;
}

- (void)openRepository {
    NSURL *url = [NSURL URLWithString:kGitHubURL];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

// Messenger swizzles -viewIsAppearing: to replace the system back button of
// every pushed controller with its own custom-view item, which has no glass.
// Taking that item off again restores the system one built from the item above.
- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    UIView *custom = self.navigationItem.leftBarButtonItem.customView;
    if (custom && [NSStringFromClass(custom.class) hasPrefix:@"MSG"]) {
        self.navigationItem.leftBarButtonItem = nil;
    }
}

#pragma mark Spacing (tight, even gaps between cards)

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return section == 0 ? 4 : 12;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return [[UIView alloc] init];
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    if ([self respondsToSelector:@selector(tableView:titleForFooterInSection:)]) {
        NSString *footer = [(id<UITableViewDataSource>)self tableView:tableView
                                             titleForFooterInSection:section];
        if (footer.length) return UITableViewAutomaticDimension;
    }
    return CGFLOAT_MIN;
}

#pragma mark Cell configuration (shared)

- (void)configureCell:(MSGPSettingsCell *)cell withRow:(NSDictionary *)row {
    BOOL disabled = [row[kRowDisabled] boolValue];

    cell.titleLabel.text = row[kRowTitle];
    cell.titleLabel.textColor = disabled ? UIColor.tertiaryLabelColor
                              : [row[kRowDanger] boolValue] ? UIColor.systemRedColor
                                                            : UIColor.labelColor;
    NSString *desc = row[kRowDesc];
    cell.descLabel.text = desc;
    cell.descLabel.hidden = (desc.length == 0);

    cell.iconView.image = MSGPSettingsIcon(row[kRowIcon]);
    cell.iconView.tintColor = row[kRowIconTint] ?: MSGPIconColor();

    NSString *type = row[kRowType];

    if ([type isEqualToString:kTypeSwitch]) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.onTintColor = MSGPTintColor();
        toggle.on = MSGPEnabled(row[kRowKey]);
        [toggle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        objc_setAssociatedObject(toggle, @selector(tag), row[kRowKey],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (row[kRowConfirm]) {
            objc_setAssociatedObject(toggle, kMSGPSwitchConfirmKey, row[kRowConfirm],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [toggle addTarget:self action:@selector(msgpToggleSwitch:)
         forControlEvents:UIControlEventValueChanged];
        [self setAccessory:toggle inCell:cell];

    } else if ([type isEqualToString:kTypeInfo]) {
        NSString *link = row[kRowLink];
        UILabel *value = [[UILabel alloc] init];
        value.text = row[kRowValue];
        value.font = MSGPFont(15, link.length ? UIFontWeightMedium : UIFontWeightRegular);
        value.textColor = link.length ? MSGPTintColor() : UIColor.labelColor;
        value.textAlignment = NSTextAlignmentRight;
        [self setAccessory:value inCell:cell];
        cell.selectionStyle = link.length ? UITableViewCellSelectionStyleDefault
                                          : UITableViewCellSelectionStyleNone;

    } else if ([row[kRowKey] isEqualToString:kActionCallRecPhotos]) {
        // A pill that reports (and, on tap, asks for) Photos access.
        BOOL granted = MSGPPhotosAccessGranted();
        UIButton *pill = [UIButton buttonWithType:UIButtonTypeCustom];
        pill.userInteractionEnabled = NO;   // the row's own tap drives it
        NSString *pillTitle = granted ? MSGPL(@"callrec.photos.granted") : MSGPL(@"callrec.photos.request");
        [pill setTitle:pillTitle forState:UIControlStateNormal];
        [pill setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        pill.titleLabel.font = MSGPFont(14, UIFontWeightSemibold);
        pill.backgroundColor = granted ? UIColor.systemGreenColor : MSGPTintColor();
        pill.layer.cornerRadius = 15.0;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
        [self setAccessory:pill inCell:cell];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;

    } else {   // action / category: value and/or chevron
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        NSMutableArray<UIView *> *pieces = [NSMutableArray array];
        NSString *value = row[kRowValue];
        if (value.length) {
            UILabel *valueLabel = [[UILabel alloc] init];
            valueLabel.font = MSGPFont(15, UIFontWeightRegular);
            valueLabel.textColor = UIColor.secondaryLabelColor;
            valueLabel.text = value;
            [pieces addObject:valueLabel];
        }
        // A row that opens a sheet of choices carries the up/down glyph instead
        // of the push chevron, so a dropdown does not read as another page.
        BOOL isPicker = [row[kRowKey] isEqualToString:kActionCacheSchedule] ||
                        [row[kRowKey] isEqualToString:kActionTabBarStyle] ||
                        [row[kRowKey] isEqualToString:kActionFontScale];
        // An action row that pushes a page of its own adds its id to this test
        // (e.g. `|| [row[kRowKey] isEqualToString:kActionAppIcon]`).
        NSString *glyph = row[kRowGlyph];
        BOOL showChevron = glyph != nil ||
                           [type isEqualToString:kTypeCategory] ||
                           row[kRowCategory] != nil ||
                           isPicker ||
                           [row[kRowKey] isEqualToString:kActionAppIcon] ||
                           [row[kRowKey] isEqualToString:kActionLanguage] ||
                           [row[kRowKey] isEqualToString:kActionCustomFont] ||
                           [row[kRowKey] isEqualToString:kActionWelcome];
        if (showChevron) {
            NSString *symbol = glyph ?: (isPicker ? @"chevron.up.chevron.down" : @"chevron.right");
            UIImageView *chevron = [[UIImageView alloc] initWithImage:
                [UIImage msgp_symbolNamed:symbol size:13 weight:UIImageSymbolWeightSemibold]];
            chevron.tintColor = UIColor.tertiaryLabelColor;
            [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [pieces addObject:chevron];
        }
        if (pieces.count) {
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:pieces];
            stack.axis = UILayoutConstraintAxisHorizontal;
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 7;
            [stack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [stack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [self setAccessory:stack inCell:cell];
        }
    }

    // The colours are what stop the user reaching for it; the flag below is
    // what actually stops the touch. Cells are reused, so the enabled case
    // resets every one of these explicitly.
    cell.contentView.alpha = disabled ? 0.4 : 1.0;
    cell.userInteractionEnabled = !disabled;
    if (disabled) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.iconView.tintColor = UIColor.tertiaryLabelColor;
    }
}

- (void)setAccessory:(UIView *)view inCell:(MSGPSettingsCell *)cell {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.accessoryContainer addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:cell.accessoryContainer.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:cell.accessoryContainer.trailingAnchor],
        [view.centerYAnchor constraintEqualToAnchor:cell.accessoryContainer.centerYAnchor],
        [view.topAnchor constraintGreaterThanOrEqualToAnchor:cell.accessoryContainer.topAnchor],
        [view.bottomAnchor constraintLessThanOrEqualToAnchor:cell.accessoryContainer.bottomAnchor],
    ]];
    // The switch sizes the container, never a constant: iOS 26 made UISwitch
    // wider than the 51x31 it had been for years, so a fixed width is a
    // conflicting required constraint and the solver picks which one loses.
    if ([view isKindOfClass:UISwitch.class]) {
        [NSLayoutConstraint activateConstraints:@[
            [view.topAnchor constraintEqualToAnchor:cell.accessoryContainer.topAnchor],
            [view.bottomAnchor constraintEqualToAnchor:cell.accessoryContainer.bottomAnchor],
        ]];
    }
}

- (void)confirmReset {
    // MSGPAlert, not UIAlertController: iOS 27 lays an alert's title and message
    // out leading-aligned and resets any alignment set beforehand while it is
    // presenting, so the text cannot be kept centred in a system alert.
    __weak __typeof(self) weakSelf = self;
    [MSGPAlert showWithTitle:MSGPL(@"reset.title")
                     message:MSGPL(@"reset.message")
                 cancelTitle:MSGPL(@"common.cancel")
                confirmTitle:MSGPL(@"reset.confirm")
                 destructive:YES
                   onConfirm:^{
        [MSGPPrefs.shared resetToDefaults];
        [weakSelf.tableView reloadData];
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.settingsReset") success:YES];
        MSGPDiag(@"settings", @"preferences reset to defaults");
    }
                    onCancel:nil];
}

- (void)clearCache {
    [MSGPCacheCleaner clearAllCachesWithCompletion:^(unsigned long long bytesFreed) {
        [MSGPToastManager.shared
            showMessage:[NSString stringWithFormat:MSGPL(@"toast.cacheCleared"),
                            [MSGPCacheCleaner formattedByteSize:bytesFreed]]
                success:YES];
    }];
}

// Write the recorded diagnostic log to a text file and hand it to the share
// sheet, so a bug report can carry it.
- (void)exportLogs {
    if (MSGPLogLineCount() == 0) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.logEmpty") success:NO];
        return;
    }
    NSURL *file = MSGPLogWriteExportFile();
    if (!file) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.logEmpty") success:NO];
        return;
    }
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)exportHistory {
    NSURL *file = [MSGPMessageMemory.shared exportFileURL];
    if (!file) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.historyEmpty") success:NO];
        return;
    }
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:share animated:YES completion:nil];
}

// Import mode hands back a copy in our own temporary directory, so the merge reads
// it without security-scoped juggling. A bundle from another account is refused.
- (void)importHistory {
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"com.apple.property-list", @"public.data"]
                                                               inMode:UIDocumentPickerModeImport];
    picker.delegate = (id)self;
    [self presentViewController:picker animated:YES completion:nil];
}

// Wipes the saved archive after a destructive confirm. One store backs both edit
// history and anti-delete, so this clears everything kept for this account.
- (void)confirmClearHistory {
    [MSGPAlert showWithTitle:MSGPL(@"alert.historyclear.title")
                     message:MSGPL(@"alert.historyclear.message")
                 cancelTitle:MSGPL(@"common.cancel")
                confirmTitle:MSGPL(@"alert.historyclear.confirm")
                 destructive:YES
                   onConfirm:^{
        [MSGPMessageMemory.shared clearAll];
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.historyCleared") success:YES];
        MSGPDiag(@"settings", @"message history cleared");
    }
                    onCancel:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    NSString *err = nil;
    BOOL ok = [MSGPMessageMemory.shared importFromPath:url.path error:&err];
    NSString *msg = ok ? MSGPL(@"toast.historyImported")
                 : [err isEqualToString:@"account-mismatch"] ? MSGPL(@"toast.historyImportMismatch")
                 : MSGPL(@"toast.historyImportFailed");
    [MSGPToastManager.shared showMessage:msg success:ok];
}

// Write the notification diagnostics to a JSON file and hand it to the share
// sheet, so a bug report can carry the readings rather than a description.
- (void)exportNotifyReport {
    NSURL *file = [MSGPNotifyDiagnostics writeReportFile];
    if (!file) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.notifyExportFailed") success:NO];
        return;
    }
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)msgpToggleSwitch:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, @selector(tag));
    if (!key) return;

    NSDictionary *confirm = objc_getAssociatedObject(sender, kMSGPSwitchConfirmKey);
    if (sender.isOn && confirm) {
        // Snapped back first, so cancelling (or dismissing the card) leaves
        // both the switch and the stored preference exactly as they were.
        [sender setOn:NO animated:NO];
        [MSGPAlert showWithTitle:confirm[kRowTitle]
                         message:confirm[@"message"]
                     cancelTitle:MSGPL(@"common.cancel")
                    confirmTitle:confirm[@"confirm"]
                     destructive:YES
                       onConfirm:^{
            [sender setOn:YES animated:YES];
            [MSGPPrefs.shared setBool:YES forKey:key];
            [MSGPPrefs.shared commit];
            if (MSGPRowGatesOtherRows(key)) [self reloadCurrentCategory];
        }
                        onCancel:nil];
        return;
    }

    [MSGPPrefs.shared setBool:sender.isOn forKey:key];
    [MSGPPrefs.shared commit];
    if (MSGPRowGatesOtherRows(key)) [self reloadCurrentCategory];
}

@end

#pragma mark - Row builders (shared helpers)

static NSDictionary *MSGPSwitchRow(NSString *key, NSString *title, NSString *desc, NSString *icon) {
    NSMutableDictionary *row = [@{ kRowType : kTypeSwitch, kRowKey : key,
                                   kRowTitle : title, kRowIcon : icon } mutableCopy];
    if (desc.length) row[kRowDesc] = desc;
    return row;
}
/// A switch that asks before it turns ON. Turning it back off never asks.
static NSDictionary *MSGPSwitchRowConfirm(NSString *key, NSString *title, NSString *desc,
                                          NSString *icon, NSString *alertTitle,
                                          NSString *alertMessage, NSString *confirmButton) {
    NSMutableDictionary *row = [MSGPSwitchRow(key, title, desc, icon) mutableCopy];
    row[kRowConfirm] = @{ kRowTitle  : alertTitle    ?: @"",
                          @"message" : alertMessage  ?: @"",
                          @"confirm" : confirmButton ?: @"" };
    return row;
}
static NSDictionary *MSGPActionRow(NSString *action, NSString *title, NSString *desc,
                                   NSString *icon, BOOL danger) {
    NSMutableDictionary *row = [@{ kRowType : kTypeAction, kRowKey : action,
                                   kRowTitle : title, kRowIcon : icon } mutableCopy];
    if (desc.length) row[kRowDesc] = desc;
    if (danger) row[kRowDanger] = @YES;
    return row;
}
static NSDictionary *MSGPInfoRow(NSString *title, NSString *value, NSString *icon, NSString *link) {
    NSMutableDictionary *row = [@{ kRowType : kTypeInfo, kRowTitle : title,
                                   kRowValue : value, kRowIcon : icon } mutableCopy];
    if (link.length) row[kRowLink] = link;
    return row;
}
/// A switch whose state changes how other rows on its page read, so the page
/// rebuilds on toggle: the launch switch freezes the schedule row, and the call
/// recording master switch freezes every row below it.
static BOOL MSGPRowGatesOtherRows(NSString *key) {
    return [key isEqualToString:MSGPKeyAutoClearCache] ||
           [key isEqualToString:MSGPKeyCallRecEnabled] ||
           [key isEqualToString:MSGPKeyHistoryEnabled] ||
           [key isEqualToString:MSGPKeyCustomFontEnabled];
}

/// Maps a stored tab-bar choice to the words for it.
static NSString *MSGPTabBarStyleLabel(NSString *style) {
    if ([style isEqualToString:@"black"]) return MSGPL(@"row.tabbarstyle.black");
    if ([style isEqualToString:@"grey"]) return MSGPL(@"row.tabbarstyle.grey");
    return MSGPL(@"row.tabbarstyle.glass");
}

static NSDictionary *MSGPTabBarStyleRow(void) {
    NSMutableDictionary *row =
        [MSGPActionRow(kActionTabBarStyle, MSGPL(@"row.tabbarstyle.title"),
                       MSGPL(@"row.tabbarstyle.desc"), @"square.on.square",
                       NO) mutableCopy];
    row[kRowValue] = MSGPTabBarStyleLabel([MSGPPrefs.shared stringForKey:MSGPKeyTabBarStyle]);
    return row;
}

/// The schedule row, carrying its current choice as the trailing value.
static NSDictionary *MSGPCacheScheduleRow(void) {
    NSMutableDictionary *row =
        [MSGPActionRow(kActionCacheSchedule, MSGPL(@"row.cacheschedule.title"),
                       MSGPL(@"row.cacheschedule.desc"), @"clock.arrow.circlepath",
                       NO) mutableCopy];

    NSString *choice = [MSGPPrefs.shared stringForKey:MSGPKeyCacheSchedule];
    if ([choice isEqualToString:@"12"]) {
        row[kRowValue] = MSGPL(@"row.cacheschedule.12h");
    } else if ([choice isEqualToString:@"24"]) {
        row[kRowValue] = MSGPL(@"row.cacheschedule.24h");
    } else {
        row[kRowValue] = MSGPL(@"row.cacheschedule.off");
    }
    // With the launch switch on, every launch already sweeps and the schedule
    // never gets a turn. Offering it there invites a change that does nothing,
    // so it is frozen instead: muted, and not tappable.
    if (MSGPEnabled(MSGPKeyAutoClearCache)) row[kRowDisabled] = @YES;
    return row;
}

static NSDictionary *MSGPSection(NSString *footer, NSArray *rows) {
    NSMutableDictionary *s = [@{ kSecRows : rows } mutableCopy];
    if (footer.length) s[kSecFooter] = footer;
    return s;
}

#pragma mark Call recording

/// Greys out and freezes a row while the master switch is off: the option has no
/// effect until recording is turned on.
static NSDictionary *MSGPGatedRow(NSDictionary *row, BOOL enabled) {
    if (enabled) return row;
    NSMutableDictionary *gated = [row mutableCopy];
    gated[kRowDisabled] = @YES;
    return gated;
}


/// The call recording category, built against the master switch so the rows it
/// gates read muted while it is off. Video calls save to a Photos album, so there
/// is no in-tweak library here.
static NSArray<NSDictionary *> *MSGPCallRecordingSections(void) {
    BOOL on = MSGPEnabled(MSGPKeyCallRecEnabled);
    return @[
        MSGPSection(MSGPL(@"footer.callrec"), @[
            MSGPSwitchRowConfirm(MSGPKeyCallRecEnabled, MSGPL(@"row.callrecenabled.title"),
                                 MSGPL(@"row.callrecenabled.desc"), @"record.circle",
                                 MSGPL(@"alert.callrec.title"),
                                 MSGPL(@"alert.callrec.message"),
                                 MSGPL(@"alert.callrec.confirm")),
        ]),
        MSGPSection(nil, @[
            MSGPGatedRow(MSGPSwitchRow(MSGPKeyCallRecAuto, MSGPL(@"row.callrecauto.title"),
                                       MSGPL(@"row.callrecauto.desc"), @"bolt.circle"), on),
            MSGPGatedRow(MSGPSwitchRow(MSGPKeyCallRecFloatingButton, MSGPL(@"row.callrecfloating.title"),
                                       MSGPL(@"row.callrecfloating.desc"), @"record.circle"), on),
        ]),
        MSGPSection(nil, @[
            MSGPGatedRow(MSGPActionRow(kActionCallRecPhotos, MSGPL(@"row.callrecphotos.title"),
                                       MSGPL(@"row.callrecphotos.desc"), @"photo.badge.plus", NO), on),
        ]),
        // Independent of recording: keeps CallKit ringing, and runs an answered
        // call in-app so the recorder can reach it, locked screen included.
        MSGPSection(MSGPL(@"footer.inappcalls"), @[
            MSGPSwitchRow(MSGPKeyInAppCalls, MSGPL(@"row.inappcalls.title"),
                          MSGPL(@"row.inappcalls.desc"), @"phone.arrow.down.left"),
        ]),
        // A guard on this device, independent of recording: it asks before a call
        // is placed, and tells nobody anything.
        MSGPSection(nil, @[
            MSGPSwitchRow(MSGPKeyCallConfirmation, MSGPL(@"row.callconfirm.title"),
                          MSGPL(@"row.callconfirm.desc"), @"phone.circle"),
        ]),
    ];
}

#pragma mark Message history

/// The message history category: a master switch that turns archiving on, then
/// the rows it gates for what to keep and the archive viewer, export and clear.
static NSArray<NSDictionary *> *MSGPMessageHistorySections(void) {
    BOOL on = MSGPEnabled(MSGPKeyHistoryEnabled);
    return @[
        MSGPSection(MSGPL(@"footer.history"), @[
            MSGPSwitchRowConfirm(MSGPKeyHistoryEnabled, MSGPL(@"row.historyenabled.title"),
                                 MSGPL(@"row.historyenabled.desc"), @"clock.arrow.circlepath",
                                 MSGPL(@"alert.history.title"),
                                 MSGPL(@"alert.history.message"),
                                 MSGPL(@"alert.history.confirm")),
        ]),
        MSGPSection(nil, @[
            MSGPGatedRow(MSGPSwitchRow(MSGPKeyHistoryKeepEdits, MSGPL(@"row.historykeepedits.title"),
                                       MSGPL(@"row.historykeepedits.desc"), @"pencil"), on),
        ]),
        MSGPSection(MSGPL(@"footer.historyportable"), @[
            MSGPGatedRow(MSGPActionRow(kActionHistoryExport, MSGPL(@"row.historyexport.title"),
                                       MSGPL(@"row.historyexport.desc"), @"square.and.arrow.up", NO), on),
            MSGPGatedRow(MSGPActionRow(kActionHistoryImport, MSGPL(@"row.historyimport.title"),
                                       MSGPL(@"row.historyimport.desc"), @"square.and.arrow.down", NO), on),
        ]),
    ];
}

#pragma mark Anti-delete

/// The anti-delete page: a self-contained switch that keeps messages other people
/// unsend (it drives its own capture, independent of edit history), then a clear
/// button that wipes the saved archive. Plist-backed for now.
static NSArray<NSDictionary *> *MSGPAntiDeleteSections(void) {
    BOOL on = MSGPEnabled(MSGPKeyKeepUnsent);
    return @[
        MSGPSection(MSGPL(@"footer.antidelete"), @[
            MSGPSwitchRow(MSGPKeyKeepUnsent, MSGPL(@"row.keepunsent.title"),
                          MSGPL(@"row.keepunsent.desc"), @"arrow.uturn.left.circle"),
        ]),
        MSGPSection(MSGPL(@"footer.historyclear"), @[
            MSGPGatedRow(MSGPActionRow(kActionHistoryClear, MSGPL(@"row.historyclear.title"),
                                       MSGPL(@"row.historyclear.desc"), @"trash", NO), on),
        ]),
    ];
}

#pragma mark Custom font

/// The custom-font category: a master switch, then the face picker and the text
/// scale, both frozen while the switch is off (they have no effect until then).
static NSArray<NSDictionary *> *MSGPCustomFontSections(void) {
    BOOL on = MSGPEnabled(MSGPKeyCustomFontEnabled);

    NSMutableDictionary *faceRow =
        [MSGPActionRow(kActionCustomFont, MSGPL(@"row.fontface.title"),
                       MSGPL(@"row.fontface.desc"), @"character.book.closed", NO) mutableCopy];
    faceRow[kRowValue] = [MSGPFontManager.shared activeDisplayName] ?: MSGPL(@"customfont.system");

    NSMutableDictionary *scaleRow =
        [MSGPActionRow(kActionFontScale, MSGPL(@"row.fontscale.title"),
                       MSGPL(@"row.fontscale.desc"), @"textformat.size", NO) mutableCopy];
    scaleRow[kRowValue] = [NSString stringWithFormat:@"%.0f%%", [MSGPFontManager.shared scalePercent]];

    return @[
        MSGPSection(MSGPL(@"footer.customfont"), @[
            MSGPSwitchRow(MSGPKeyCustomFontEnabled, MSGPL(@"row.customfontenabled.title"),
                          MSGPL(@"row.customfontenabled.desc"), @"textformat"),
        ]),
        MSGPSection(nil, @[
            MSGPGatedRow(faceRow, on),
            MSGPGatedRow(scaleRow, on),
        ]),
    ];
}

#pragma mark - Category definitions

/// A check's icon and tint: a tick when it passes, a cross when it fails, a
/// question mark when it could not be answered.
static void MSGPNotifyGlyph(MSGPNotifyState state, NSString **icon, UIColor **tint) {
    *icon = @"questionmark.circle.fill";
    *tint = UIColor.systemGrayColor;
    if (state == MSGPNotifyStatePass) { *icon = @"checkmark.seal.fill"; *tint = UIColor.systemGreenColor; }
    else if (state == MSGPNotifyStateFail) { *icon = @"xmark.seal.fill"; *tint = UIColor.systemRedColor; }
}

/// A check's sub-rows: its child checks, or a single row repeating the check at
/// the top of its own page so the footer below has something to be about.
static NSArray<NSDictionary *> *MSGPNotifyCheckRows(MSGPNotifyCheck *check) {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    NSArray<MSGPNotifyCheck *> *items = check.children.count ? check.children : @[ check ];
    for (MSGPNotifyCheck *item in items) {
        NSString *icon; UIColor *tint;
        MSGPNotifyGlyph(item.state, &icon, &tint);
        NSMutableDictionary *row = [MSGPInfoRow(item.title, item.value, icon, nil) mutableCopy];
        row[kRowIconTint] = tint;
        if (check.children.count) row[kRowDesc] = item.detail;  // the key it read
        [rows addObject:row];
    }
    return rows;
}

/// The notification diagnostics page: one row per check, each a tick or cross
/// opening a page that explains it, then an Export Report row under a summary
/// footer built from the same results.
static NSArray<NSDictionary *> *MSGPNotifyDiagnosticSections(void) {
    NSArray<MSGPNotifyCheck *> *checks = [MSGPNotifyDiagnostics checks];
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    for (MSGPNotifyCheck *check in checks) {
        NSString *icon; UIColor *tint;
        MSGPNotifyGlyph(check.state, &icon, &tint);
        [rows addObject:@{
            kRowType : kTypeCategory,
            kRowTitle : check.title,
            kRowDesc : check.value,
            kRowIcon : icon,
            kRowIconTint : tint,
            kRowGlyph : @"info.circle.fill",
            kRowCategory : @[ MSGPSection(check.detail, MSGPNotifyCheckRows(check)) ],
        }];
    }
    NSString *footer = [NSString stringWithFormat:@"%@\n\n%@",
                                 [MSGPNotifyDiagnostics summaryOf:checks],
                                 MSGPL(@"footer.notifyexport")];
    NSArray<NSDictionary *> *exportRows = @[
        MSGPActionRow(kActionNotifyExport, MSGPL(@"row.notifyexport.title"),
                      MSGPL(@"row.notifyexport.desc"), @"square.and.arrow.up", NO) ];
    return @[ MSGPSection(nil, rows), MSGPSection(footer, exportRows) ];
}

// A row that pushes its own page: the same shape a top-level category has, so the
// detail controller opens it the same way. Used to nest a feature under Privacy.
static NSDictionary *MSGPNavRow(NSString *title, NSString *desc, NSString *icon,
                                NSArray<NSDictionary *> *sections) {
    return @{ kRowType : kTypeCategory, kRowTitle : title, kRowDesc : desc ?: @"",
              kRowIcon : icon, kRowCategory : sections };
}

static NSArray<NSDictionary *> *MSGPStoriesSections(void) {
    return @[
        MSGPSection(nil, @[
            MSGPSwitchRow(MSGPKeyWatchStoriesAnonymously, MSGPL(@"row.watchstories.title"),
                          MSGPL(@"row.watchstories.desc"), @"eyeglasses"),
        ]),
        MSGPSection(nil, @[
            MSGPSwitchRow(MSGPKeyHideReplyBar, MSGPL(@"row.hidereplybar.title"),
                          MSGPL(@"row.hidereplybar.desc"), @"text.bubble"),
            MSGPSwitchRow(MSGPKeyNoAutoAdvance, MSGPL(@"row.noautoadvance.title"),
                          MSGPL(@"row.noautoadvance.desc"), @"forward.end"),
            MSGPSwitchRow(MSGPKeyLoopStories, MSGPL(@"row.loopstories.title"),
                          MSGPL(@"row.loopstories.desc"), @"repeat.circle"),
        ]),
    ];
}

// Privacy is the hub: its own on-this-device options, then the capture and
// monitoring features (stories, edit history, call recording) nested under it.
static NSArray<NSDictionary *> *MSGPPrivacySections(void) {
    return @[
        MSGPSection(nil, @[
            MSGPSwitchRow(MSGPKeyReadChatsAnonymously, MSGPL(@"row.readchats.title"),
                          MSGPL(@"row.readchats.desc"), @"eye.slash"),
            MSGPSwitchRow(MSGPKeyNoScreenshotDetection, MSGPL(@"row.noscreenshot.title"),
                          MSGPL(@"row.noscreenshot.desc"), @"camera.viewfinder"),
            MSGPSwitchRow(MSGPKeyAllowScreenCapture, MSGPL(@"row.allowcapture.title"),
                          MSGPL(@"row.allowcapture.desc"), @"camera.on.rectangle"),
            MSGPSwitchRow(MSGPKeyHideInstants, MSGPL(@"row.hideinstants.title"),
                          MSGPL(@"row.hideinstants.desc"), @"eye.slash"),
        ]),
        MSGPSection(nil, @[
            MSGPNavRow(MSGPL(@"cat.stories.title"), MSGPL(@"cat.stories.summary"),
                       @"eye", MSGPStoriesSections()),
            MSGPNavRow(MSGPL(@"cat.history.title"), MSGPL(@"cat.history.summary"),
                       @"clock.arrow.circlepath", MSGPMessageHistorySections()),
            MSGPNavRow(MSGPL(@"cat.antidelete.title"), MSGPL(@"cat.antidelete.summary"),
                       @"arrow.uturn.left.circle", MSGPAntiDeleteSections()),
            MSGPNavRow(MSGPL(@"cat.callrec.title"), MSGPL(@"cat.callrec.summary"),
                       @"record.circle", MSGPCallRecordingSections()),
        ]),
    ];
}

/// The categories as written: each has a title, summary, menu glyph, and the
/// grouped sections shown on its own page. Read through MSGPCategories(), which
/// decides the order they are shown in.
static NSArray<NSDictionary *> *MSGPCategoryCatalog(void) {
    return @[
        @{ kRowTitle : MSGPL(@"cat.appearance.title"), kRowDesc : MSGPL(@"cat.appearance.summary"),
           kRowIcon : @"magic", kRowCategory : @[
            MSGPSection(nil, @[
                MSGPActionRow(kActionAppIcon, MSGPL(@"row.appicon.title"),
                              MSGPL(@"row.appicon.desc"), @"app.badge", NO),
                MSGPTabBarStyleRow(),
                MSGPNavRow(MSGPL(@"cat.customfont.title"), MSGPL(@"cat.customfont.summary"),
                           @"character.book.closed", MSGPCustomFontSections()),
            ]),
        ]},
        @{ kRowTitle : MSGPL(@"cat.chrome.title"), kRowDesc : MSGPL(@"cat.chrome.summary"),
           kRowIcon : @"square.grid.2x2", kRowCategory : @[
            MSGPSection(nil, @[
                MSGPSwitchRow(MSGPKeyHideMetaAI, MSGPL(@"row.hidemetaai.title"),
                              MSGPL(@"row.hidemetaai.desc"), @"sparkles"),
                MSGPSwitchRow(MSGPKeyHideAlsoFromMeta, MSGPL(@"row.hidealsofrommeta.title"),
                              MSGPL(@"row.hidealsofrommeta.desc"), @"rectangle.stack"),
                MSGPSwitchRow(MSGPKeyHidePeopleYouMayKnow, MSGPL(@"row.hidepymk.title"),
                              MSGPL(@"row.hidepymk.desc"), @"person.2.slash"),
            ]),
            MSGPSection(nil, @[
                MSGPSwitchRow(MSGPKeyHidePeopleTab, MSGPL(@"row.hidepeopletab.title"),
                              MSGPL(@"row.hidepeopletab.desc"), @"person.2"),
                MSGPSwitchRow(MSGPKeyHideNotificationsTab, MSGPL(@"row.hidenotificationstab.title"),
                              MSGPL(@"row.hidenotificationstab.desc"), @"bell"),
            ]),
        ]},
        @{ kRowTitle : MSGPL(@"cat.media.title"), kRowDesc : MSGPL(@"cat.media.summary"),
           kRowIcon : @"photo.on.rectangle", kRowCategory : @[
            // Quality, sending above receiving.
            MSGPSection(nil, @[
                MSGPSwitchRow(MSGPKeyUploadHDPhotos, MSGPL(@"row.uploadhd.title"),
                              MSGPL(@"row.uploadhd.desc"), @"photo.badge.checkmark"),
                MSGPSwitchRow(MSGPKeyDownloadHDMedia, MSGPL(@"row.downloadhd.title"),
                              MSGPL(@"row.downloadhd.desc"), @"arrow.down.circle"),
            ]),
            // What an open piece of media allows.
            MSGPSection(nil, @[
                MSGPSwitchRow(MSGPKeySaveOnLongPress, MSGPL(@"row.savelongpress.title"),
                              MSGPL(@"row.savelongpress.desc"), @"square.and.arrow.down"),
                MSGPSwitchRow(MSGPKeyUnlimitedViewOnce, MSGPL(@"row.unlimitedviewonce.title"),
                              MSGPL(@"row.unlimitedviewonce.desc"), @"eye.circle"),
            ]),
        ]},
        @{ kRowTitle : MSGPL(@"cat.privacy.title"), kRowDesc : MSGPL(@"cat.privacy.summary"),
           kRowIcon : @"incognito", kRowCategory : MSGPPrivacySections() },
        @{ kRowTitle : MSGPL(@"cat.notifications.title"), kRowDesc : MSGPL(@"cat.notifications.summary"),
           kRowIcon : @"bell.badge", kRowCategory : MSGPNotifyDiagnosticSections() },
        @{ kRowTitle : MSGPL(@"cat.general.title"), kRowDesc : MSGPL(@"cat.general.summary"),
           kRowIcon : @"setting", kRowCategory : @[
            // Everything the app does day to day in one card: behaviour, cache,
            // updates; the two that act on the tweak itself kept apart, since one
            // of them resets everything.
            MSGPSection(nil, @[
                MSGPSwitchRow(MSGPKeyLinksInSafari, MSGPL(@"row.linksinsafari.title"),
                              MSGPL(@"row.linksinsafari.desc"), @"safari.fill"),
                MSGPActionRow(kActionLanguage, MSGPL(@"row.language.title"), nil, @"globe", NO),
                MSGPSwitchRow(MSGPKeyAutoClearCache, MSGPL(@"row.autoclear.title"), nil,
                              @"arrow.triangle.2.circlepath"),
                MSGPCacheScheduleRow(),
                MSGPActionRow(kActionClearCache, MSGPL(@"row.clearcache.title"), nil,
                              @"trash.fill", NO),
                MSGPSwitchRow(MSGPKeyNotifyUpdates, MSGPL(@"row.notifyupdates.title"),
                              MSGPL(@"row.notifyupdates.desc"), @"bell.badge"),
                MSGPActionRow(kActionCheckUpdate, MSGPL(@"row.checkupdate.title"),
                              MSGPL(@"row.checkupdate.desc"), @"arrow.down.circle", NO),
            ]),
            MSGPSection(nil, @[
                MSGPActionRow(kActionWelcome, MSGPL(@"row.welcome.title"), nil,
                              @"hand.wave.fill", NO),
                MSGPActionRow(kActionReset, MSGPL(@"row.reset.title"), nil,
                              @"arrow.counterclockwise", YES),
            ]),
        ]},
        @{ kRowTitle : MSGPL(@"cat.subscriber.title"), kRowDesc : MSGPL(@"cat.subscriber.summary"),
           kRowIcon : @"crown.fill", kRowCategory : @[
            MSGPSection(MSGPL(@"footer.metaplus"), @[
                MSGPSwitchRowConfirm(MSGPKeyMetaPlus, MSGPL(@"row.metaplus.title"),
                                     MSGPL(@"row.metaplus.desc"), @"crown.fill",
                                     MSGPL(@"alert.metaplus.title"),
                                     MSGPL(@"alert.metaplus.message"),
                                     MSGPL(@"alert.metaplus.confirm")),
            ]),
        ]},
        @{ kRowTitle : MSGPL(@"cat.logs.title"), kRowDesc : MSGPL(@"cat.logs.summary"),
           kRowIcon : @"ladybug.fill", kRowCategory : @[
            MSGPSection(nil, @[
                MSGPInfoRow(MSGPL(@"logs.recordedlines"),
                            [NSString stringWithFormat:@"%lu", (unsigned long)MSGPLogLineCount()],
                            @"doc.text", nil),
                MSGPSwitchRow(MSGPKeyLogsKeep, MSGPL(@"row.logskeep.title"),
                              MSGPL(@"row.logskeep.desc"), @"tray.and.arrow.down.fill"),
                MSGPActionRow(kActionLogExport, MSGPL(@"row.logexport.title"),
                              MSGPL(@"row.logexport.desc"), @"square.and.arrow.up", NO),
                MSGPActionRow(kActionLogClear, MSGPL(@"row.logclear.title"),
                              MSGPL(@"row.logclear.desc"), @"trash.fill", NO),
            ]),
        ]},
    ];
}

/// The categories in the order the catalog lists them: grouped by hand so related
/// features sit together, rather than alphabetically. Nothing depends on the
/// position: a pushed page is matched back to its category by glyph, never index.
static NSArray<NSDictionary *> *MSGPCategories(void) {
    return MSGPCategoryCatalog();
}

#pragma mark - Category detail page

@interface MSGPSettingsDetailController : MSGPTableController <UIDocumentPickerDelegate>
- (instancetype)initWithCategory:(NSDictionary *)category;
@end

@implementation MSGPSettingsDetailController {
    NSDictionary *_category;
    NSArray<NSDictionary *> *_sections;
}

- (instancetype)initWithCategory:(NSDictionary *)category {
    if ((self = [super init])) {
        _category = category;
        _sections = category[kRowCategory];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _category[kRowTitle];
}

// Refresh on appear so the Photos-permission pill reflects a grant made in the
// system Settings app after we sent the user there.
- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self.tableView reloadData];
}

- (NSArray<NSDictionary *> *)rowsInSection:(NSInteger)section {
    return _sections[section][kSecRows];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self rowsInSection:section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _sections[section][kSecFooter];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSGPSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellIdentifier forIndexPath:indexPath];
    [self configureCell:cell withRow:[self rowsInSection:indexPath.section][indexPath.row]];
    return cell;
}

// Asks for read-write Photos access (needed for the "Messenger Plus" album). If it
// was already decided and denied, iOS will not prompt again, so open Settings. The
// pill is refreshed on return via viewIsAppearing.
- (void)requestPhotosPermission {
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    if (status == PHAuthorizationStatusNotDetermined) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite
                                                   handler:^(__unused PHAuthorizationStatus granted) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self.tableView reloadData]; });
        }];
        return;
    }
    if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) return;
    NSURL *settings = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    if (settings && [UIApplication.sharedApplication canOpenURL:settings]) {
        [UIApplication.sharedApplication openURL:settings options:@{} completionHandler:nil];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = [self rowsInSection:indexPath.section][indexPath.row];
    if ([row[kRowType] isEqualToString:kTypeCategory]) {
        [self.navigationController pushViewController:
            [[MSGPSettingsDetailController alloc] initWithCategory:row] animated:YES];
        return;
    }
    if (![row[kRowType] isEqualToString:kTypeAction]) return;
    // userInteractionEnabled already stops a tap; this is the guard for anything
    // that reaches the delegate another way, such as an accessibility action.
    if ([row[kRowDisabled] boolValue]) return;
    NSString *action = row[kRowKey];

    if ([action isEqualToString:kActionReset]) {
        [self confirmReset];
        return;
    }
    if ([action isEqualToString:kActionAppIcon]) {
        [self.navigationController pushViewController:[[MSGPAppIconController alloc] init]
                                             animated:YES];
    } else if ([action isEqualToString:kActionCustomFont]) {
        [self.navigationController pushViewController:[[MSGPFontController alloc] init]
                                             animated:YES];
    } else if ([action isEqualToString:kActionFontScale]) {
        [self presentFontScalePicker];
    } else if ([action isEqualToString:kActionCallRecPhotos]) {
        [self requestPhotosPermission];
    } else if ([action isEqualToString:kActionLanguage]) {
        [self.navigationController pushViewController:[[MSGPLanguageController alloc] init]
                                             animated:YES];
    } else if ([action isEqualToString:kActionClearCache]) {
        [self clearCache];
    } else if ([action isEqualToString:kActionCacheSchedule]) {
        [self presentCacheSchedulePicker];
    } else if ([action isEqualToString:kActionTabBarStyle]) {
        [self presentTabBarStylePicker];
    } else if ([action isEqualToString:kActionWelcome]) {
        // Settings is in the way of a full-screen sheet, so it goes first.
        [self dismissViewControllerAnimated:YES
                                 completion:^{ [MSGPWelcomeController present]; }];
    } else if ([action isEqualToString:kActionCheckUpdate]) {
        [MSGPUpdateChecker checkManually];
    } else if ([action isEqualToString:kActionLogExport]) {
        [self exportLogs];
    } else if ([action isEqualToString:kActionNotifyExport]) {
        [self exportNotifyReport];
    } else if ([action isEqualToString:kActionHistoryExport]) {
        [self exportHistory];
    } else if ([action isEqualToString:kActionHistoryImport]) {
        [self importHistory];
    } else if ([action isEqualToString:kActionHistoryClear]) {
        [self confirmClearHistory];
    } else if ([action isEqualToString:kActionLogClear]) {
        MSGPLogClear();
        // Rebuild the page so the recorded-line count drops to 0 at once, rather
        // than showing the pre-clear count until the user leaves and comes back.
        [self reloadCurrentCategory];
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.logCleared") success:YES];
    }
}

- (void)reloadCurrentCategory {
    NSString *icon = _category[kRowIcon];
    for (NSDictionary *category in MSGPCategories()) {
        if ([category[kRowIcon] isEqualToString:icon]) {
            _category = category;
            _sections = category[kRowCategory];
            break;
        }
    }
    self.title = _category[kRowTitle];
    [self.tableView reloadData];
}

// Re-localize when returning from a pushed page (e.g. the language picker).
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadCurrentCategory];
}

/// What the floating tab bar is made of.
- (void)presentTabBarStylePicker {
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:MSGPL(@"row.tabbarstyle.title")
                         message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];

    __weak __typeof(self) weakSelf = self;
    for (NSString *value in @[ @"glass", @"black", @"grey" ]) {
        [sheet addAction:[UIAlertAction actionWithTitle:MSGPTabBarStyleLabel(value)
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *a) {
            [MSGPPrefs.shared setString:value forKey:MSGPKeyTabBarStyle];
            [MSGPPrefs.shared commit];
            [weakSelf reloadCurrentCategory];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:MSGPL(@"common.cancel")
                                             style:UIAlertActionStyleCancel handler:nil]];
    sheet.view.tintColor = UIColor.systemBlueColor;
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:sheet animated:YES completion:nil];
}

/// How often the automatic sweep runs.
- (void)presentCacheSchedulePicker {
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:MSGPL(@"row.cacheschedule.title")
                         message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];

    __weak __typeof(self) weakSelf = self;
    void (^choose)(NSString *) = ^(NSString *value) {
        [MSGPPrefs.shared setString:value forKey:MSGPKeyCacheSchedule];
        [MSGPPrefs.shared commit];
        [weakSelf reloadCurrentCategory];
    };
    NSArray<NSArray<NSString *> *> *choices = @[
        @[ @"24",  MSGPL(@"row.cacheschedule.24h") ],
        @[ @"12",  MSGPL(@"row.cacheschedule.12h") ],
        @[ @"off", MSGPL(@"row.cacheschedule.off") ],
    ];
    for (NSArray<NSString *> *choice in choices) {
        NSString *value = choice.firstObject;
        [sheet addAction:[UIAlertAction actionWithTitle:choice.lastObject
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *a) { choose(value); }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:MSGPL(@"common.cancel")
                                             style:UIAlertActionStyleCancel handler:nil]];
    sheet.view.tintColor = UIColor.systemBlueColor;

    // iPad: anchor the popover to the centre of the screen, or it crashes for
    // want of a source view.
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:sheet animated:YES completion:nil];
}

/// How large Messenger's text is drawn, as a percentage of its usual size.
- (void)presentFontScalePicker {
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:MSGPL(@"row.fontscale.title")
                         message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];

    __weak __typeof(self) weakSelf = self;
    for (NSNumber *percent in @[ @80, @90, @100, @110, @125, @150, @175, @200 ]) {
        NSString *title = [NSString stringWithFormat:@"%@%%", percent];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *a) {
            [MSGPFontManager.shared setScalePercent:percent.doubleValue];
            [weakSelf reloadCurrentCategory];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:MSGPL(@"common.cancel")
                                             style:UIAlertActionStyleCancel handler:nil]];
    sheet.view.tintColor = UIColor.systemBlueColor;
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:sheet animated:YES completion:nil];
}

@end

#pragma mark - Top-level menu

// A row matches the search when its title or description contains the query.
static BOOL MSGPRowMatchesQuery(NSDictionary *row, NSString *query, NSStringCompareOptions options) {
    NSString *title = row[kRowTitle];
    NSString *desc = row[kRowDesc];
    return (title.length && [title rangeOfString:query options:options].location != NSNotFound) ||
           (desc.length && [desc rangeOfString:query options:options].location != NSNotFound);
}

@interface MSGPSettingsMenuController : MSGPTableController
@end

@implementation MSGPSettingsMenuController {
    NSArray<NSArray<NSDictionary *> *> *_sections;  // menu sections of rows
    NSString *_query;                               // live search text, empty when idle
    MSGPSearchBar *_search;                         // floats over the list, not inside it
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MSGPL(@"nav.settings");
    self.navigationItem.leftBarButtonItem =
        [[MSGPBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.left"]
                                           style:UIBarButtonItemStylePlain
                                          target:self action:@selector(dismissSettings)];
    self.navigationItem.leftBarButtonItem.tintColor = MSGPTintColor();
    // The root of a full-screen modal has nothing to pop, so the system back
    // swipe does nothing here; a left-edge pan dismisses it instead.
    UIScreenEdgePanGestureRecognizer *edge = [[UIScreenEdgePanGestureRecognizer alloc]
        initWithTarget:self action:@selector(edgeSwipeBack:)];
    edge.edges = UIRectEdgeLeft;
    [self.view addGestureRecognizer:edge];

    UIEdgeInsets insets = self.tableView.contentInset;
    insets.bottom += MSGPSearchBar.reservedHeight;
    self.tableView.contentInset = insets;
    self.tableView.verticalScrollIndicatorInsets = insets;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    [self rebuild];
}

/// The bar belongs to the navigation view, not to this screen: a table
/// controller's own view is the table, where a pinned subview is content and
/// scrolls away with it. Installed once the navigation stack exists.
- (void)installSearchBar {
    if (_search) return;
    UIView *host = self.navigationController.view ?: self.view;
    __weak __typeof(self) weakSelf = self;
    _search = [MSGPSearchBar barInView:host placeholder:MSGPL(@"search.placeholder")];
    _search.onChange = ^(NSString *query) { [weakSelf searchFor:query]; };
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    _search.hidden = YES;
}

- (void)dealloc {
    [_search removeFromSuperview];
}

- (void)searchFor:(NSString *)query {
    if ([query isEqualToString:_query ?: @""]) return;
    _query = query;
    [self rebuild];
    [self.tableView reloadData];
    if (self.tableView.numberOfSections) {
        [self.tableView scrollRectToVisible:CGRectMake(0, 0, 1, 1) animated:NO];
    }
}

/// Every row of every category whose title or description carries the query,
/// each tagged with the page it came from so a tap can land there.
- (void)rebuildSearchResults {
    NSStringCompareOptions options = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSMutableArray *results = [NSMutableArray array];

    for (NSDictionary *category in MSGPCategories()) {
        NSString *name = category[kRowTitle];
        if ([name rangeOfString:_query options:options].location != NSNotFound) {
            [results addObject:@{
                kRowType : kTypeCategory,
                kRowTitle : name,
                kRowDesc : category[kRowDesc] ?: @"",
                kRowIcon : category[kRowIcon] ?: @"gear",
                kRowCategory : category[kRowCategory],
            }];
        }
        for (NSDictionary *section in category[kRowCategory]) {
            for (NSDictionary *row in section[kSecRows]) {
                if (MSGPRowMatchesQuery(row, _query, options)) {
                    NSMutableDictionary *result = [row mutableCopy];
                    result[kRowOwner] = category;
                    [results addObject:result];
                }
                // A nested feature keeps its own toggles one level deeper, so search
                // those too and route a hit back to the nested page.
                if ([row[kRowType] isEqualToString:kTypeCategory] && row[kRowCategory]) {
                    for (NSDictionary *sub in row[kRowCategory]) {
                        for (NSDictionary *subrow in sub[kSecRows]) {
                            if (!MSGPRowMatchesQuery(subrow, _query, options)) continue;
                            NSMutableDictionary *result = [subrow mutableCopy];
                            result[kRowOwner] = row;
                            [results addObject:result];
                        }
                    }
                }
            }
        }
    }

    _sections = results.count
                    ? @[ results ]
                    : @[ @[ MSGPInfoRow(MSGPL(@"search.empty"), @"", @"magnifyingglass", nil) ] ];
}

- (void)edgeSwipeBack:(UIScreenEdgePanGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateEnded &&
        [gesture translationInView:self.view].x > 60) {
        [self dismissSettings];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self installSearchBar];
    _search.hidden = NO;
    [self rebuild];
    [self.tableView reloadData];
}

- (void)rebuild {
    if (_query.length) {
        [self rebuildSearchResults];
        return;
    }

    NSMutableArray *categoryRows = [NSMutableArray array];
    for (NSDictionary *category in MSGPCategories()) {
        [categoryRows addObject:@{
            kRowType : kTypeCategory,
            kRowTitle : category[kRowTitle],
            kRowDesc : category[kRowDesc],
            kRowIcon : category[kRowIcon],
            kRowCategory : category[kRowCategory],
        }];
    }

    // Versions are auto-detected, never hardcoded: Messenger's from the host
    // app's Info.plist, ours from the control file (via the MSGP_VERSION macro).
    NSString *msgrVersion =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"-";
    NSString *osVersion = [NSString stringWithFormat:@"%@ %@",
                           UIDevice.currentDevice.systemName,
                           UIDevice.currentDevice.systemVersion];

    NSMutableArray *sections = [NSMutableArray array];

    // Omitted entirely while the catalog is empty, so the skeleton does not
    // show an empty card above the info card.
    if (categoryRows.count) [sections addObject:categoryRows];

    [sections addObject:@[
        MSGPInfoRow(MSGPL(@"info.developer"), @"S. SHAJON", @"people", nil),
        MSGPInfoRow(MSGPL(@"info.github"), kGitHubOwner, @"github", kGitHubURL),
        MSGPInfoRow(MSGPL(@"info.telegram"), @"@ReFacebookPlus", @"telegram", kTelegramURL),
        MSGPInfoRow(MSGPL(@"info.plusVersion"), MSGP_VERSION, @"logo", nil),
        MSGPInfoRow(MSGPL(@"info.appVersion"), msgrVersion, @"messenger", nil),
        MSGPInfoRow(MSGPL(@"info.iosVersion"), osVersion, @"gear", nil),
        MSGPInfoRow(MSGPL(@"info.deviceName"), MSGPDeviceDisplayName(), @"iphone", nil),
    ]];

    // Several options only take effect on a fresh launch, so this sits right
    // under the info card as the one-tap way to force-close the app.
    [sections addObject:@[
        MSGPActionRow(kActionSuspend, MSGPL(@"row.suspend.title"), MSGPL(@"row.suspend.desc"),
                      @"power", NO),
    ]];

    _sections = sections;
}

- (void)dismissSettings {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_sections[section].count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSGPSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellIdentifier forIndexPath:indexPath];
    [self configureCell:cell withRow:_sections[indexPath.section][indexPath.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[indexPath.section][indexPath.row];

    // A result that is not a switch is reached on its own page, where the rest
    // of its section gives it context.
    NSDictionary *owner = row[kRowOwner];
    if (owner && ![row[kRowType] isEqualToString:kTypeSwitch]) {
        [self.navigationController pushViewController:
            [[MSGPSettingsDetailController alloc] initWithCategory:owner] animated:YES];
        return;
    }

    if ([row[kRowType] isEqualToString:kTypeCategory]) {
        [self.navigationController pushViewController:
            [[MSGPSettingsDetailController alloc] initWithCategory:row] animated:YES];
        return;
    }
    if ([row[kRowKey] isEqualToString:kActionReset]) {
        [self confirmReset];
        return;
    }
    if ([row[kRowKey] isEqualToString:kActionSuspend]) {
        [self suspendApp];
        return;
    }
    NSString *link = row[kRowLink];
    if (link.length) {
        NSURL *url = [NSURL URLWithString:link];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
}

/// Force-closes Messenger: suspends it to the background (so it animates away
/// like a normal home-button exit), then terminates the process. Reopening gives
/// a clean, fresh launch that applies any options which only take effect at start.
- (void)suspendApp {
    UIApplication *app = UIApplication.sharedApplication;
    if ([app respondsToSelector:@selector(suspend)]) {
        [app performSelector:@selector(suspend)];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ exit(0); });
}

@end

#pragma mark - Public entry

@implementation MSGPSettingsController

+ (void)presentFromViewController:(UIViewController *)viewController {
    UIViewController *host = viewController ?: [MSGPSheetPresenter topViewController];
    while (host.presentedViewController) host = host.presentedViewController;
    if (!host) return;

    MSGPSettingsMenuController *menu = [[MSGPSettingsMenuController alloc] init];
    UINavigationController *navigation =
        [[UINavigationController alloc] initWithRootViewController:menu];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    // Paint the container black up front so the panel slides in already-dark.
    navigation.view.backgroundColor = MSGPPanelColor();
    [host presentViewController:navigation animated:YES completion:nil];
}

@end
