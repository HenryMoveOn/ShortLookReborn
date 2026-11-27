#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Appends one line to the on-device diagnostic log (/private/var/tmp/shortlookReborn.log).
void SLLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/// Truncates the diagnostic log.
void SLResetLog(void);

@interface SLBannerPresenter : NSObject

+ (instancetype)shared;

- (void)reloadSettings;
- (BOOL)isEnabled;

- (void)presentWithBundleID:(nullable NSString *)bundleID
                    appName:(nullable NSString *)appName
                      title:(nullable NSString *)title
                       body:(nullable NSString *)body;

/// Shows a sample banner, ignoring the enabled switch. Used to exercise the layout.
- (void)presentTestBanner;

@end

NS_ASSUME_NONNULL_END
