#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <notify.h>

// The preference bundle runs inside the Preferences app, where these classes live.
// Declared locally so the build needs no private headers; the symbols resolve at
// load time (the bundle is linked with -undefined dynamic_lookup).

@interface PSViewController : UIViewController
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

@interface ShortLookRootListController : PSListController
@end

@implementation ShortLookRootListController {
    NSArray *_loadedSpecifiers;
}

- (NSArray *)specifiers {
    if (_loadedSpecifiers == nil) {
        _loadedSpecifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _loadedSpecifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ShortLook Reborn";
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
}

- (void)previewBanner:(id)sender {
    (void)sender;
    notify_post(SL_TEST_NOTE);
}

@end
