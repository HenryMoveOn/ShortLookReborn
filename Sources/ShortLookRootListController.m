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

// PSListController implements the table delegate itself; the declaration only lets the
// subclass hand the callback back to it.
@interface PSListController (SLDisplayForwarding)
- (void)tableView:(UITableView *)tableView
    willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath;
@end

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

#define SL_PREFS_DOMAIN CFSTR(APELIN_PACKAGE_ID)
#define SL_PREFS_NOTE APELIN_PACKAGE_ID "/changed"
#define SL_TEST_NOTE APELIN_PACKAGE_ID ".test"

#define SL_PREFS_LOG_PATH "/private/var/tmp/shortlookReborn.prefs.log"

// The slider's range: two to twelve seconds, one second at a time.
static const double kSLDelayMin = 2.0;
static const double kSLDelayMax = 12.0;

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

@interface ShortLookRootListController : PSListController
@end

@interface ShortLookRootListController ()
- (void)syncDelaySliderToValue:(double)value;
- (void)refreshDelayValue;
@end

@implementation ShortLookRootListController {
    NSArray *_loadedSpecifiers;
    __weak UITableViewCell *_delayCell;
    __weak UIButton *_delayValueButton;
    BOOL _syncingSlider;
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
        if (_loadedSpecifiers.count && [self valueForKey:@"_specifiers"] == nil) {
            @try {
                [self setValue:_loadedSpecifiers forKey:@"_specifiers"];
            } @catch (NSException *exception) {
                SLPrefsLog(@"_specifiers store failed: %@", exception.reason);
            }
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
    if (_syncingSlider) {
        // Our own write back to the slider's thumb; nothing changed for the user.
        return;
    }
    id stored = value;
    if ([key isEqualToString:@"dismissDelay"] && [value isKindOfClass:[NSNumber class]]) {
        double raw = [value doubleValue];
        double number = raw;
        // A slider may hand over its 0...1 position instead of the value itself.
        if (raw > 0.0 && raw <= 1.0) {
            number = kSLDelayMin + raw * (kSLDelayMax - kSLDelayMin);
        } else if (raw < kSLDelayMin - 0.5) {
            // PSListController also writes on its own — a fresh slider sends 0 while the
            // pane loads. Storing that would quietly cut the delay to two seconds.
            SLPrefsLog(@"dismissDelay ignored out-of-range write %@", value);
            [self syncDelaySliderToValue:[self delayValue]];
            return;
        }
        number = round(number);
        if (number < kSLDelayMin) {
            number = kSLDelayMin;
        }
        if (number > kSLDelayMax) {
            number = kSLDelayMax;
        }
        stored = @(number);
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)stored, SL_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(SL_PREFS_DOMAIN);
    notify_post(SL_PREFS_NOTE);
    SLPrefsLog(@"set %@ = %@", key, stored);
    if ([key isEqualToString:@"dismissDelay"]) {
        // The slider hands over unrounded positions; put the thumb where the stored
        // whole second is, so what the pane shows and what the tweak uses agree.
        [self syncDelaySliderToValue:[stored doubleValue]];
    }
}

/// Moves the slider's thumb onto the stored value without going through the setter
/// again, and refreshes the seconds shown beside it.
- (void)syncDelaySliderToValue:(double)value {
    UITableViewCell *cell = _delayCell;
    if (cell) {
        id current = nil;
        @try {
            current = [cell valueForKey:@"value"];
        } @catch (NSException *exception) {
            current = nil;
        }
        BOOL differs = ![current isKindOfClass:[NSNumber class]] ||
                       fabs([current doubleValue] - value) > 0.01;
        if (differs) {
            _syncingSlider = YES;
            @try {
                [cell setValue:@(value) forKey:@"value"];
            } @catch (NSException *exception) {
                SLPrefsLog(@"slider value update failed: %@", exception.reason);
            }
            _syncingSlider = NO;
        }
    }
    [self refreshDelayValue];
}

#pragma mark - delay slider

- (double)delayValue {
    double value = 6.0;
    CFPropertyListRef stored = CFPreferencesCopyAppValue(CFSTR("dismissDelay"), SL_PREFS_DOMAIN);
    if (stored) {
        if (CFGetTypeID(stored) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)stored, kCFNumberDoubleType, &value);
        }
        CFRelease(stored);
    }
    if (value > 0.0 && value <= 1.0) {
        value = kSLDelayMin + value * (kSLDelayMax - kSLDelayMin);
    }
    if (value < kSLDelayMin) {
        value = kSLDelayMin;
    }
    if (value > kSLDelayMax) {
        value = kSLDelayMax;
    }
    return value;
}

- (void)refreshDelayValue {
    UITableViewCell *cell = _delayCell;
    if (!cell) {
        return;
    }
    UIButton *button = (UIButton *)cell.accessoryView;
    if (![button isKindOfClass:[UIButton class]]) {
        return;
    }
    _delayValueButton = button;
    [button setTitle:[NSString stringWithFormat:@"%.0f 秒", [self delayValue]]
            forState:UIControlStateNormal];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshDelayValue];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    static SEL displaySelector = NULL;
    if (!displaySelector) {
        displaySelector = NSSelectorFromString(@"tableView:willDisplayCell:forRowAtIndexPath:");
    }
    if ([PSListController instancesRespondToSelector:displaySelector]) {
        [super tableView:tableView willDisplayCell:cell forRowAtIndexPath:indexPath];
    }
    if (![NSStringFromClass([cell class]) containsString:@"Slider"]) {
        return;
    }
    _delayCell = cell;
    UIButton *button = (UIButton *)cell.accessoryView;
    if (![button isKindOfClass:[UIButton class]]) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:15.0
                                                                weight:UIFontWeightSemibold];
        [button setTitleColor:[UIColor secondaryLabelColor] forState:UIControlStateNormal];
        [button addTarget:self
                   action:@selector(editDelayValue:)
         forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *press =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(editDelayValue:)];
        press.minimumPressDuration = 0.35;
        [button addGestureRecognizer:press];
        cell.accessoryView = button;
    }
    _delayValueButton = button;
    [self refreshDelayValue];
}

- (void)editDelayValue:(id)sender {
    (void)sender;
    double current = [self delayValue];
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"停留时间"
                                            message:@"横幅停留多少秒后自动消失（2–12 秒）"
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.keyboardType = UIKeyboardTypeNumberPad;
        textField.textAlignment = NSTextAlignmentCenter;
        textField.text = [NSString stringWithFormat:@"%.0f", current];
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        double typed = alert.textFields.firstObject.text.doubleValue;
        if (typed < kSLDelayMin) {
            typed = kSLDelayMin;
        }
        if (typed > kSLDelayMax) {
            typed = kSLDelayMax;
        }
        [weakSelf applyDelayValue:typed];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)applyDelayValue:(double)value {
    CFPreferencesSetAppValue(CFSTR("dismissDelay"),
                             (__bridge CFPropertyListRef)@(value),
                             SL_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(SL_PREFS_DOMAIN);
    notify_post(SL_PREFS_NOTE);
    SLPrefsLog(@"dismissDelay typed as %.0f", value);
    [self syncDelaySliderToValue:value];
}

- (void)previewBanner:(id)sender {
    (void)sender;
    notify_post(SL_TEST_NOTE);
    SLPrefsLog(@"preview requested");
}

@end