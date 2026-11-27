#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <notify.h>
#include <stdarg.h>

// The preference bundle runs inside the Preferences app, where these classes live.
// Declared locally so the build needs no private headers; the symbols resolve at
// load time (the bundle is linked with -undefined dynamic_lookup).

@interface PSViewController : UIViewController
- (NSBundle *)bundle;
- (void)setBundle:(NSBundle *)bundle;
@end

@interface PSListController : PSViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (NSArray *)specifiers;
- (id)readPreferenceValue:(id)specifier;
- (void)setPreferenceValue:(id)value specifier:(id)specifier;
@end

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

// A cell drawn by this bundle rather than by Preferences: the private slider cell
// ignores its specifier's range and shows no number, so the row carries its own
// slider and its own seconds label.
@interface PSTableCell : UITableViewCell
- (instancetype)initWithStyle:(long)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(id)specifier;
- (void)setSpecifier:(id)specifier;
- (id)specifier;
- (void)refreshCellContentsWithSpecifier:(id)specifier;
@end

#define SL_PREFS_DOMAIN CFSTR(APELIN_PACKAGE_ID)
#define SL_PREFS_NOTE APELIN_PACKAGE_ID "/changed"
#define SL_TEST_NOTE APELIN_PACKAGE_ID ".test"

#define SL_PREFS_LOG_PATH "/private/var/tmp/shortlookReborn.prefs.log"

// The slider's range: two to ten seconds, one second at a time.
static const double kSLDelayMin = 2.0;
static const double kSLDelayMax = 10.0;

// Preferences keeps no log history we can read afterwards, so the pane explains
// itself in a file while it loads.
static void SLPrefsLog(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);

    NSLog(@"[ShortLookPrefs] %@", message);

    NSString *line = [NSString stringWithFormat:@"%@\n", message];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSFileManager *manager = [NSFileManager defaultManager];
    if (![manager fileExistsAtPath:@SL_PREFS_LOG_PATH]) {
        [manager createFileAtPath:@SL_PREFS_LOG_PATH contents:data attributes:nil];
        return;
    }
    @try {
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:@SL_PREFS_LOG_PATH];
        if (handle) {
            [handle seekToEndOfFile];
            [handle writeData:data];
            [handle closeFile];
        }
    } @catch (NSException *exception) {
        NSLog(@"[ShortLookPrefs] log write failed: %@", exception.reason);
    }
}

static double SLStoredDelay(NSString *key, double fallback) {
    if (![key isKindOfClass:[NSString class]] || key.length == 0) {
        return fallback;
    }
    double value = fallback;
    CFPropertyListRef stored = CFPreferencesCopyAppValue((__bridge CFStringRef)key, SL_PREFS_DOMAIN);
    if (stored) {
        if (CFGetTypeID(stored) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)stored, kCFNumberDoubleType, &value);
        }
        CFRelease(stored);
    }
    // An older build could leave the slider's own 0...1 position behind; treat that as
    // a position in seconds rather than as a one second delay.
    if (value > 0.0 && value <= 1.0) {
        value = kSLDelayMin + value * (kSLDelayMax - kSLDelayMin);
    }
    return MIN(kSLDelayMax, MAX(kSLDelayMin, round(value)));
}

static void SLStoreDelay(NSString *key, double value) {
    if (![key isKindOfClass:[NSString class]] || key.length == 0) {
        return;
    }
    double whole = MIN(kSLDelayMax, MAX(kSLDelayMin, round(value)));
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)@(whole),
                             SL_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(SL_PREFS_DOMAIN);
    notify_post(SL_PREFS_NOTE);
    SLPrefsLog(@"%@ = %.0f seconds", key, whole);
}

#pragma mark - delay slider cell

@interface SLDelayCell : PSTableCell
@end

@implementation SLDelayCell {
    UILabel *_nameLabel;
    UILabel *_valueLabel;
    UISlider *_slider;
    id _specifier;
    NSString *_prefKey;
    double _rangeMin;
    double _rangeMax;
    double _fallback;
    BOOL _settingValue;
}

- (instancetype)initWithStyle:(long)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(id)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        [self sl_buildSubviews];
        [self sl_applySpecifier:specifier];
    }
    return self;
}

- (void)sl_buildSubviews {
    if (_slider) {
        return;
    }
    self.selectionStyle = UITableViewCellSelectionStyleNone;

    _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _nameLabel.text = @"停留时间";
    _nameLabel.font = [UIFont systemFontOfSize:17.0];
    _nameLabel.textColor = [UIColor labelColor];
    [self.contentView addSubview:_nameLabel];

    _valueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:15.0
                                                        weight:UIFontWeightSemibold];
    _valueLabel.textColor = [UIColor secondaryLabelColor];
    _valueLabel.textAlignment = NSTextAlignmentRight;
    _valueLabel.adjustsFontSizeToFitWidth = YES;
    _valueLabel.minimumScaleFactor = 0.8;
    [self.contentView addSubview:_valueLabel];

    _slider = [[UISlider alloc] initWithFrame:CGRectZero];
    _slider.continuous = YES;
    [_slider addTarget:self
                action:@selector(sliderMoved:)
      forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self
                action:@selector(sliderLetGo:)
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                       UIControlEventTouchCancel];
    [self.contentView addSubview:_slider];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    CGFloat inset = 16.0;
    CGFloat valueWidth = 54.0;

    _nameLabel.frame = CGRectMake(inset, 0.0, 86.0, height);
    _valueLabel.frame = CGRectMake(width - inset - valueWidth, 0.0, valueWidth, height);

    CGFloat sliderX = CGRectGetMaxX(_nameLabel.frame) + 12.0;
    CGFloat sliderWidth = CGRectGetMinX(_valueLabel.frame) - 12.0 - sliderX;
    _slider.frame = CGRectMake(sliderX, (height - 31.0) / 2.0, MAX(60.0, sliderWidth), 31.0);
}

- (void)setSpecifier:(id)specifier {
    [super setSpecifier:specifier];
    [self sl_applySpecifier:specifier];
}

- (void)refreshCellContentsWithSpecifier:(id)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self sl_applySpecifier:specifier];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self sl_reloadValue];
}

- (void)sl_applySpecifier:(id)specifier {
    if (!specifier) {
        return;
    }
    [self sl_buildSubviews];
    _specifier = specifier;

    id key = [(PSSpecifier *)specifier propertyForKey:@"key"];
    _prefKey = [key isKindOfClass:[NSString class]] && [key length] ? key : @"dismissDelay";

    id minimum = [(PSSpecifier *)specifier propertyForKey:@"minValue"];
    id maximum = [(PSSpecifier *)specifier propertyForKey:@"maxValue"];
    id fallback = [(PSSpecifier *)specifier propertyForKey:@"default"];
    _rangeMin = [minimum isKindOfClass:[NSNumber class]] ? [minimum doubleValue] : kSLDelayMin;
    _rangeMax = [maximum isKindOfClass:[NSNumber class]] ? [maximum doubleValue] : kSLDelayMax;
    if (_rangeMax <= _rangeMin) {
        _rangeMin = kSLDelayMin;
        _rangeMax = kSLDelayMax;
    }
    _fallback = [fallback isKindOfClass:[NSNumber class]] ? [fallback doubleValue] : 6.0;

    _settingValue = YES;
    _slider.minimumValue = (float)_rangeMin;
    _slider.maximumValue = (float)_rangeMax;
    _settingValue = NO;

    [self sl_reloadValue];
}

- (void)sl_reloadValue {
    if (!_slider) {
        return;
    }
    double value = SLStoredDelay(_prefKey, _fallback);
    value = MIN(_rangeMax, MAX(_rangeMin, round(value)));
    _settingValue = YES;
    _slider.value = (float)value;
    _settingValue = NO;
    _valueLabel.text = [NSString stringWithFormat:@"%.0f 秒", value];
}

- (void)sliderMoved:(UISlider *)slider {
    if (_settingValue) {
        return;
    }
    // The thumb follows the finger, the number follows the thumb, whole seconds only.
    double value = MIN(_rangeMax, MAX(_rangeMin, round([slider value])));
    _valueLabel.text = [NSString stringWithFormat:@"%.0f 秒", value];
}

- (void)sliderLetGo:(UISlider *)slider {
    if (_settingValue) {
        return;
    }
    double value = MIN(_rangeMax, MAX(_rangeMin, round([slider value])));
    _settingValue = YES;
    slider.value = (float)value;
    _settingValue = NO;
    _valueLabel.text = [NSString stringWithFormat:@"%.0f 秒", value];
    SLStoreDelay(_prefKey, value);
}

- (void)dealloc {
    [_slider removeTarget:self action:NULL forControlEvents:UIControlEventAllEvents];
}

@end

#pragma mark - root pane

@interface ShortLookRootListController : PSListController
@end

@implementation ShortLookRootListController {
    NSArray *_loadedSpecifiers;
}

- (NSArray *)specifiers {
    // PSListController reads its specifiers from its own bundle; PreferenceLoader
    // normally sets that, but the pane stays empty when it did not, so fall back to
    // the bundle this class was loaded from.
    NSBundle *ownBundle = [NSBundle bundleForClass:[self class]];
    NSBundle *currentBundle = nil;
    if ([self respondsToSelector:@selector(bundle)]) {
        currentBundle = [self bundle];
    }
    SLPrefsLog(@"specifiers asked: controller=%@ bundle=%@ own=%@",
               NSStringFromClass([self class]),
               currentBundle.bundlePath ?: @"(nil)",
               ownBundle.bundlePath ?: @"(nil)");
    if (!currentBundle && ownBundle && [self respondsToSelector:@selector(setBundle:)]) {
        [self setBundle:ownBundle];
        SLPrefsLog(@"bundle was nil, set to %@", ownBundle.bundlePath);
    }

    if (_loadedSpecifiers == nil) {
        _loadedSpecifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        SLPrefsLog(@"loadSpecifiersFromPlistName returned %lu items",
                   (unsigned long)_loadedSpecifiers.count);
        // PSListController also reads its private _specifiers directly, so store the
        // same array there whatever this subclass hands back.
        @try {
            [self setValue:_loadedSpecifiers forKey:@"_specifiers"];
        } @catch (NSException *exception) {
            SLPrefsLog(@"_specifiers store failed: %@", exception.reason);
        }
    }
    return _loadedSpecifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ShortLook Reborn";
    SLPrefsLog(@"viewDidLoad, title=%@", self.title);
}

- (id)readPreferenceValue:(id)specifier {
    NSString *key = [(PSSpecifier *)specifier propertyForKey:@"key"];
    id fallback = [(PSSpecifier *)specifier propertyForKey:@"default"];
    if (![key isKindOfClass:[NSString class]] || key.length == 0) {
        return fallback;
    }
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, SL_PREFS_DOMAIN);
    if (!value) {
        return fallback;
    }
    return (__bridge_transfer id)value;
}

- (void)setPreferenceValue:(id)value specifier:(id)specifier {
    NSString *key = [(PSSpecifier *)specifier propertyForKey:@"key"];
    if (![key isKindOfClass:[NSString class]] || key.length == 0) {
        return;
    }
    // The delay has a cell of its own that stores whole seconds; the value the
    // framework reads from a slider is not a delay and is ignored here.
    if ([key isEqualToString:@"dismissDelay"]) {
        return;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value,
                             SL_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(SL_PREFS_DOMAIN);
    notify_post(SL_PREFS_NOTE);
    SLPrefsLog(@"set %@ = %@", key, value);
}

- (void)previewBanner:(id)sender {
    (void)sender;
    notify_post(SL_TEST_NOTE);
    SLPrefsLog(@"preview requested");
}

@end
