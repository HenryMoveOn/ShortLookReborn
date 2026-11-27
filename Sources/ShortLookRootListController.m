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

#define SL_PREFS_DOMAIN CFSTR(APELIN_PACKAGE_ID)
#define SL_PREFS_NOTE APELIN_PACKAGE_ID "/changed"
#define SL_TEST_NOTE APELIN_PACKAGE_ID ".test"

#define SL_PREFS_LOG_PATH "/private/var/tmp/shortlookReborn.prefs.log"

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
    id stored = value;
    if ([key isEqualToString:@"dismissDelay"] && [value isKindOfClass:[NSNumber class]]) {
        double number = [value doubleValue];
        // A slider may hand over its 0...1 position instead of the value itself.
        if (number > 0.0 && number <= 1.0) {
            stored = @(2.0 + number * 10.0);
        }
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)stored, SL_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(SL_PREFS_DOMAIN);
    notify_post(SL_PREFS_NOTE);
    SLPrefsLog(@"set %@ = %@", key, stored);
}

- (void)previewBanner:(id)sender {
    (void)sender;
    notify_post(SL_TEST_NOTE);
    SLPrefsLog(@"preview requested");
}

@end