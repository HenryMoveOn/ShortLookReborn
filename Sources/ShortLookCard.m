#import "ShortLookCard.h"

#import <QuartzCore/QuartzCore.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>

#define SL_LOG_PATH "/private/var/tmp/shortlookReborn.log"
#define SL_TEST_NOTE "com.moveon.shortlookreborn.test"
#define SL_PREFS_NOTE APELIN_PACKAGE_ID "/changed"

#pragma mark - log

void SLResetLog(void) {
    [[NSFileManager defaultManager] createFileAtPath:@SL_LOG_PATH
                                            contents:[NSData data]
                                          attributes:nil];
}

void SLLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    static NSDateFormatter *formatter;
    static dispatch_once_t formatterOnce;
    dispatch_once(&formatterOnce, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *line = [NSString stringWithFormat:@"[%@] %@",
                      [formatter stringFromDate:[NSDate date]], body];

    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });

    [lock lock];
    NSString *path = @SL_LOG_PATH;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [[NSFileManager defaultManager] createFileAtPath:path
                                                contents:[NSData data]
                                              attributes:nil];
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    @try {
        [handle seekToEndOfFile];
        [handle writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    } @catch (__unused NSException *exception) {
    }
    [lock unlock];
}

#if SL_DEBUG_TRIGGER
/// Debug aid only: logs the methods of one SpringBoard class whose selector mentions any
/// of the given words, so a private method can be found in the log without a disassembler.
static void SLLogMethods(NSString *className, NSString *keywords) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        SLLog(@"[methods] %@ is not in this process", className);
        return;
    }
    NSArray<NSString *> *words = [keywords componentsSeparatedByString:@" "];
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    unsigned int found = 0;
    for (unsigned int i = 0; i < count; i++) {
        NSString *name = NSStringFromSelector(method_getName(methods[i]));
        for (NSString *word in words) {
            if (word.length > 0 && [name rangeOfString:word].location != NSNotFound) {
                SLLog(@"[methods] %@ %@", className, name);
                found++;
                break;
            }
        }
    }
    free(methods);
    SLLog(@"[methods] %@: %u of %u", className, found, count);
}

/// Debug aid only: logs a class's instance variable names, to see what a SpringBoard object
/// keeps around (a coordinator, a window, a controller) that it exposes no getter for.
static void SLLogIvars(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        SLLog(@"[ivars] %@ is not in this process", className);
        return;
    }
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList(cls, &count);
    for (unsigned int i = 0; i < count; i++) {
        const char *name = ivar_getName(ivars[i]);
        const char *type = ivar_getTypeEncoding(ivars[i]);
        SLLog(@"[ivars] %@ %s %s", className, name ? name : "?", type ? type : "?");
    }
    free(ivars);
    SLLog(@"[ivars] %@: %u", className, count);
}
#endif

#pragma mark - preferences

static BOOL SLPrefBool(NSString *key, BOOL fallback) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        CFSTR(APELIN_PACKAGE_ID));
    BOOL result = fallback;
    if (value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
            result = CFBooleanGetValue((CFBooleanRef)value);
        } else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            int number = 0;
            CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &number);
            result = (number != 0);
        }
        CFRelease(value);
    }
    return result;
}

static double SLPrefDouble(NSString *key, double fallback) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        CFSTR(APELIN_PACKAGE_ID));
    double result = fallback;
    if (value) {
        if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &result);
        }
        CFRelease(value);
    }
    return result;
}

#pragma mark - screen state

static id SLSharedInstance(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        return nil;
    }
    for (NSString *selectorName in @[@"sharedInstanceIfExists", @"sharedInstance"]) {
        SEL selector = NSSelectorFromString(selectorName);
        if (![cls respondsToSelector:selector]) {
            continue;
        }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id instance = [cls performSelector:selector];
#pragma clang diagnostic pop
        if (instance) {
            return instance;
        }
    }
    return nil;
}

static BOOL SLReadBool(id target, NSString *selectorName, BOOL *found) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:selector]) {
        return NO;
    }
    if (found) {
        *found = YES;
    }
    return ((BOOL (*)(id, SEL))objc_msgSend)(target, selector);
}

static unsigned long long SLReadUnsigned(id target, NSString *selectorName, BOOL *found) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:selector]) {
        return 0;
    }
    if (found) {
        *found = YES;
    }
    return ((unsigned long long (*)(id, SEL))objc_msgSend)(target, selector);
}

// Everything SpringBoard will tell us about the display and the lock screen, sampled
// together: no single one of these answers reliably on every iOS build, so the
// decision is made from the whole picture.
typedef struct {
    BOOL backlightKnown;
    BOOL screenOn;
    BOOL lockKnown;
    BOOL uiLocked;
    BOOL visibleKnown;
    BOOL lockVisible;
    BOOL aggregateKnown;
    unsigned long long aggregateLockState;
} SLDeviceState;

static SLDeviceState SLReadDeviceState(void) {
    SLDeviceState state = {0};
    id backlight = SLSharedInstance(@"SBBacklightController");
    state.screenOn = SLReadBool(backlight, @"screenIsOn", &state.backlightKnown);
    id lockManager = SLSharedInstance(@"SBLockScreenManager");
    state.uiLocked = SLReadBool(lockManager, @"isUILocked", &state.lockKnown);
    state.lockVisible = SLReadBool(lockManager, @"isLockScreenVisible", &state.visibleKnown);
    id aggregator = SLSharedInstance(@"SBLockStateAggregator");
    state.aggregateLockState = SLReadUnsigned(aggregator, @"lockState", &state.aggregateKnown);
    return state;
}

static BOOL SLStateIsLocked(SLDeviceState state) {
    if (state.lockKnown && state.uiLocked) {
        return YES;
    }
    if (state.visibleKnown && state.lockVisible) {
        return YES;
    }
    if (state.aggregateKnown && state.aggregateLockState != 0) {
        return YES;
    }
    return NO;
}

static void SLLogDeviceState(NSString *tag, SLDeviceState state) {
    SLLog(@"[state] %@ backlight=%d uiLocked=%d lockVisible=%d aggregate=%lld",
          tag,
          state.backlightKnown ? (int)state.screenOn : -1,
          state.lockKnown ? (int)state.uiLocked : -1,
          state.visibleKnown ? (int)state.lockVisible : -1,
          state.aggregateKnown ? (long long)state.aggregateLockState : -1);
}

// ShortLook answers a notification only while the phone is asleep, drawing over the
// dark display instead of over whatever the user is doing: the backlight is off, or
// the screen is up but still locked. An unlocked phone keeps the system's own banner.
static BOOL SLStateIsAsleep(SLDeviceState state) {
    if (state.backlightKnown && !state.screenOn) {
        return YES;
    }
    return SLStateIsLocked(state);
}

#pragma mark - app metadata

@interface UIImage (ShortLookIcons)
+ (nullable UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier
                                                       format:(int)format
                                                        scale:(CGFloat)scale;
@end

static NSString *SLAppNameForBundle(NSString *bundleID) {
    if (bundleID.length == 0) {
        return @"通知";
    }
    NSString *name = nil;
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    if (proxyClass) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        @try {
            id proxy = [proxyClass performSelector:NSSelectorFromString(@"applicationProxyForIdentifier:")
                                        withObject:bundleID];
            if (proxy) {
                id candidate = [proxy performSelector:NSSelectorFromString(@"localizedName")];
                if ([candidate isKindOfClass:[NSString class]]) {
                    name = candidate;
                }
            }
        } @catch (__unused NSException *exception) {
        }
#pragma clang diagnostic pop
    }
    return name.length ? name : bundleID;
}

static NSMutableDictionary<NSString *, id> *SLIconCache(void) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    return cache;
}

// The format number is undocumented, and a higher one does not mean a bigger icon:
// the common formats hand back a 64pt image, which is thin for a 96pt card. Every
// candidate format is asked once per bundle and the largest image wins.
static UIImage *SLIconForBundle(NSString *bundleID) {
    if (bundleID.length == 0 || ![UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        return nil;
    }

    NSMutableDictionary *cache = SLIconCache();
    id cached = cache[bundleID];
    if (cached) {
        return (cached == [NSNull null]) ? nil : cached;
    }

    UIImage *best = nil;
    int bestFormat = -1;
    for (int format = 0; format <= 12; format++) {
        UIImage *icon = nil;
        @try {
            icon = [UIImage _applicationIconImageForBundleIdentifier:bundleID format:format scale:3.0];
        } @catch (__unused NSException *exception) {
            icon = nil;
        }
        if (icon.size.width < 1.0 || icon.size.height < 1.0) {
            continue;
        }
        SLLog(@"[icon] format=%d %.0fx%.0f@%.0fx", format, icon.size.width, icon.size.height, icon.scale);
        if (!best || icon.size.width > best.size.width + 0.5) {
            best = icon;
            bestFormat = format;
        }
    }
    SLLog(@"[icon] %@ -> format %d %.0fpt", bundleID, bestFormat, best ? best.size.width : 0.0);
    cache[bundleID] = best ? (id)best : (id)[NSNull null];
    return best;
}

#pragma mark - icon view

@interface SLIconView : UIView
@property (nonatomic, strong, nullable) UIImage *iconImage;
@property (nonatomic, copy, nullable) NSString *fallbackText;
@end

@implementation SLIconView {
    UIImageView *_imageView;
    UILabel *_label;
    CAGradientLayer *_gradient;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 24;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        // No box behind the icon: the app's own icon is the whole picture, on the black
        // of the card, so nothing is drawn around it.
        self.backgroundColor = [UIColor clearColor];

        _gradient = [CAGradientLayer layer];
        _gradient.colors = @[(id)[UIColor colorWithRed:0.28 green:0.44 blue:0.95 alpha:1.0].CGColor,
                             (id)[UIColor colorWithRed:0.58 green:0.30 blue:0.92 alpha:1.0].CGColor];
        _gradient.startPoint = CGPointMake(0.0, 0.0);
        _gradient.endPoint = CGPointMake(1.0, 1.0);
        _gradient.hidden = YES;
        [self.layer addSublayer:_gradient];

        _imageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _imageView.contentMode = UIViewContentModeScaleAspectFill;
        _imageView.clipsToBounds = YES;
        _imageView.hidden = YES;
        [self addSubview:_imageView];

        _label = [[UILabel alloc] initWithFrame:CGRectZero];
        _label.font = [UIFont systemFontOfSize:44 weight:UIFontWeightBold];
        _label.textColor = [UIColor whiteColor];
        _label.textAlignment = NSTextAlignmentCenter;
        [self addSubview:_label];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _gradient.frame = self.bounds;
    _imageView.frame = self.bounds;
    _label.frame = self.bounds;
}

- (void)setIconImage:(UIImage *)iconImage {
    _iconImage = iconImage;
    _imageView.image = iconImage;
    _imageView.hidden = (iconImage == nil);
    _label.hidden = (iconImage != nil);
    _gradient.hidden = (iconImage != nil);
}

- (void)setFallbackText:(NSString *)fallbackText {
    _fallbackText = [fallbackText copy];
    _label.text = fallbackText.length ? [fallbackText substringToIndex:1].uppercaseString : @"\u2022";
}

@end

#pragma mark - banner view

@interface SLBannerView : UIView
@property (nonatomic, copy, nullable) void (^onDismiss)(BOOL byUser);
@property (nonatomic, assign) NSTimeInterval dismissDelay;
- (instancetype)initWithAppName:(nullable NSString *)appName
                          title:(nullable NSString *)title
                           body:(nullable NSString *)body
                          image:(nullable UIImage *)image;
- (void)showAnimated;
- (void)showImmediately;
- (void)dismissAnimatedByUser:(BOOL)byUser;
@end

@implementation SLBannerView {
    UIView *_backdrop;
    UIView *_cardBox;
    UIVisualEffectView *_card;
    NSTimer *_timer;
    BOOL _dismissing;
}

static UILabel *SLMakeLabel(NSString *text, UIFont *font, UIColor *color, NSUInteger lines, CGFloat kern) {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = font;
    label.textColor = color;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = (NSInteger)lines;
    if (kern > 0.0 && text.length) {
        NSMutableAttributedString *attributed = [[NSMutableAttributedString alloc] initWithString:text];
        [attributed addAttribute:NSKernAttributeName value:@(kern) range:NSMakeRange(0, text.length)];
        label.attributedText = attributed;
    } else {
        label.text = text;
    }
    return label;
}

- (instancetype)initWithAppName:(NSString *)appName
                          title:(NSString *)title
                           body:(NSString *)body
                          image:(UIImage *)image {
    self = [super initWithFrame:CGRectZero];
    if (!self) {
        return nil;
    }
    self.backgroundColor = [UIColor clearColor];

    // The card is only shown while the phone sleeps, so its backdrop is the darkest
    // black the OLED can draw: no blur, no dimming layer, whole pixels off.
    _backdrop = [[UIView alloc] initWithFrame:CGRectZero];
    _backdrop.backgroundColor = [UIColor blackColor];
    [self addSubview:_backdrop];

    _cardBox = [[UIView alloc] initWithFrame:CGRectZero];
    _cardBox.translatesAutoresizingMaskIntoConstraints = NO;
    _cardBox.layer.shadowColor = [UIColor blackColor].CGColor;
    _cardBox.layer.shadowOpacity = 0.38f;
    _cardBox.layer.shadowRadius = 30.0;
    _cardBox.layer.shadowOffset = CGSizeMake(0.0, 16.0);
    [self addSubview:_cardBox];

    _card = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    _card.layer.cornerRadius = 34.0;
    _card.layer.cornerCurve = kCACornerCurveContinuous;
    _card.layer.borderWidth = 0.5;
    _card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
    _card.clipsToBounds = YES;
    [_cardBox addSubview:_card];

    UIView *content = _card.contentView;

    NSString *name = appName.length ? appName : @"通知";
    NSString *headline = title.length ? title : name;
    if (body.length == 0) {
        body = nil;
    }

    SLIconView *icon = [[SLIconView alloc] initWithFrame:CGRectZero];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.iconImage = image;
    icon.fallbackText = name;
    [content addSubview:icon];

    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray array];

    UILabel *appLabel = SLMakeLabel(name.localizedUppercaseString,
                                    [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold],
                                    [UIColor colorWithWhite:1 alpha:0.62],
                                    1,
                                    1.4);

    UILabel *titleLabel = SLMakeLabel(headline,
                                      [UIFont systemFontOfSize:27.0 weight:UIFontWeightBold],
                                      [UIColor whiteColor],
                                      2,
                                      0.0);

    UILabel *bodyLabel = body.length ? SLMakeLabel(body,
                                                   [UIFont systemFontOfSize:17.0 weight:UIFontWeightRegular],
                                                   [UIColor colorWithWhite:1 alpha:0.84],
                                                   3,
                                                   0.0) : nil;

    [constraints addObject:[icon.topAnchor constraintEqualToAnchor:content.topAnchor constant:28.0]];
    [constraints addObject:[icon.centerXAnchor constraintEqualToAnchor:content.centerXAnchor]];
    [constraints addObject:[icon.widthAnchor constraintEqualToConstant:96.0]];
    [constraints addObject:[icon.heightAnchor constraintEqualToConstant:96.0]];

    UIView *previous = icon;
    CGFloat gaps[3] = {16.0, 8.0, 8.0};
    NSArray<UILabel *> *labels = appLabel && titleLabel ? @[appLabel, titleLabel] : @[titleLabel];
    if (bodyLabel) {
        labels = [labels arrayByAddingObject:bodyLabel];
    }
    for (NSUInteger index = 0; index < labels.count; index++) {
        UILabel *label = labels[index];
        [content addSubview:label];
        [constraints addObject:[label.topAnchor constraintEqualToAnchor:previous.bottomAnchor
                                                               constant:gaps[MIN(index, (NSUInteger)2)]]];
        [constraints addObject:[label.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:26.0]];
        [constraints addObject:[label.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-26.0]];
        previous = label;
    }
    [constraints addObject:[previous.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-28.0]];

    [constraints addObject:[_card.topAnchor constraintEqualToAnchor:_cardBox.topAnchor]];
    [constraints addObject:[_card.bottomAnchor constraintEqualToAnchor:_cardBox.bottomAnchor]];
    [constraints addObject:[_card.leadingAnchor constraintEqualToAnchor:_cardBox.leadingAnchor]];
    [constraints addObject:[_card.trailingAnchor constraintEqualToAnchor:_cardBox.trailingAnchor]];

    [constraints addObject:[_cardBox.centerXAnchor constraintEqualToAnchor:self.centerXAnchor]];
    [constraints addObject:[NSLayoutConstraint constraintWithItem:_cardBox
                                                       attribute:NSLayoutAttributeCenterY
                                                       relatedBy:NSLayoutRelationEqual
                                                          toItem:self
                                                       attribute:NSLayoutAttributeCenterY
                                                      multiplier:0.88
                                                        constant:0.0]];

    NSLayoutConstraint *width = [_cardBox.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-44.0];
    width.priority = 999;
    [constraints addObject:width];
    [constraints addObject:[_cardBox.widthAnchor constraintLessThanOrEqualToConstant:430.0]];
    [constraints addObject:[_cardBox.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:22.0]];
    [constraints addObject:[_cardBox.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-22.0]];

    [NSLayoutConstraint activateConstraints:constraints];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    [self addGestureRecognizer:tap];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [_cardBox addGestureRecognizer:pan];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _backdrop.frame = self.bounds;
    _cardBox.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_cardBox.bounds cornerRadius:34.0].CGPath;
}

- (void)showAnimated {
    self.alpha = 0.0;
    _cardBox.transform = CGAffineTransformMakeScale(1.08, 1.08);
    [UIView animateWithDuration:0.26 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.alpha = 1.0;
    } completion:nil];
    [UIView animateWithDuration:0.55 delay:0.0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self->_cardBox.transform = CGAffineTransformIdentity;
    } completion:nil];
    [self startDismissTimer];
}

- (void)showImmediately {
    self.alpha = 1.0;
    _cardBox.transform = CGAffineTransformIdentity;
    [self startDismissTimer];
}

- (void)startDismissTimer {
    if (self.dismissDelay > 0.5) {
        __weak typeof(self) weakSelf = self;
        _timer = [NSTimer scheduledTimerWithTimeInterval:self.dismissDelay repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            [weakSelf dismissAnimatedByUser:NO];
        }];
    }
}

- (void)dismissAnimatedByUser:(BOOL)byUser {
    if (_dismissing) {
        return;
    }
    _dismissing = YES;
    [_timer invalidate];
    _timer = nil;
    self.userInteractionEnabled = NO;
    // A notification wakes the screen to show this card, so the card puts it back to
    // sleep when it leaves on its own; a tap instead leaves the screen on, showing the
    // lock screen the notification woke it for.
    BOOL user = byUser;
    [UIView animateWithDuration:0.24 delay:0.0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.alpha = 0.0;
        self->_cardBox.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL finished) {
        (void)finished;
        if (self.onDismiss) {
            self.onDismiss(user);
        }
    }];
}

- (void)handleTap:(__unused UITapGestureRecognizer *)recognizer {
    [self dismissAnimatedByUser:YES];
}

- (void)handlePan:(UIPanGestureRecognizer *)recognizer {
    CGPoint translation = [recognizer translationInView:self];
    if (recognizer.state == UIGestureRecognizerStateChanged) {
        CGFloat offset = MIN(0.0, translation.y);
        _cardBox.transform = CGAffineTransformMakeTranslation(0.0, offset);
        self.alpha = 1.0 - MIN(0.9, (-offset) / 360.0);
    } else if (recognizer.state == UIGestureRecognizerStateEnded ||
               recognizer.state == UIGestureRecognizerStateCancelled) {
        CGPoint velocity = [recognizer velocityInView:self];
        if (translation.y < -70.0 || velocity.y < -600.0) {
            [self dismissAnimatedByUser:YES];
        } else {
            [UIView animateWithDuration:0.32 delay:0.0 usingSpringWithDamping:0.8 initialSpringVelocity:0.0 options:0 animations:^{
                self->_cardBox.transform = CGAffineTransformIdentity;
                self.alpha = 1.0;
            } completion:nil];
        }
    }
}

@end

#pragma mark - power

// The card is only drawn while the phone sleeps, so the display it appears on is one the
// notification woke a moment before, and SpringBoard dims and blanks that display again
// after a few seconds: well before a card with a ten second delay is over. The display
// is therefore held lit while the card is up, and put back to sleep when the card leaves
// on its own. A card the user taps leaves the lock screen the wake was for.

static id SLBacklightController(void) {
    return SLSharedInstance(@"SBBacklightController");
}

/// Whether a call is ringing, being answered or being talked on. While one is, the display
/// is not this tweak's to touch: a card or its black sheet would sit over the call screen,
/// and a side button press silences a ringtone.
static BOOL SLDeviceIsInACall(void) {
    Class callCenterClass = NSClassFromString(@"TUCallCenter");
    if (callCenterClass && [callCenterClass respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id center = ((id (*)(id, SEL))objc_msgSend)(callCenterClass,
                                                    NSSelectorFromString(@"sharedInstance"));
        if (center) {
            SEL incomingSelector = NSSelectorFromString(@"incomingCall");
            if ([center respondsToSelector:incomingSelector] &&
                ((id (*)(id, SEL))objc_msgSend)(center, incomingSelector) != nil) {
                return YES;
            }
            SEL hasCalls = NSSelectorFromString(@"hasCurrentCalls");
            if ([center respondsToSelector:hasCalls] &&
                ((BOOL (*)(id, SEL))objc_msgSend)(center, hasCalls)) {
                return YES;
            }
        }
    }
    // Whatever draws the call, it does so in a window of its own: SpringBoard names it.
    for (UIScene *sceneObject in [UIApplication sharedApplication].connectedScenes) {
        if (![sceneObject isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)sceneObject).windows) {
            if (window.hidden) {
                continue;
            }
            NSString *className = NSStringFromClass([window class]);
            if ([className containsString:@"IncomingCall"] || [className containsString:@"CallAlert"]) {
                return YES;
            }
        }
    }
    return NO;
}

static void SLKeepDisplayAwake(NSTimeInterval seconds) {
    id backlight = SLBacklightController();
    SEL selector = NSSelectorFromString(@"preventIdleSleepForNumberOfSeconds:");
    if (!backlight || ![backlight respondsToSelector:selector]) {
        SLLog(@"[power] no preventIdleSleepForNumberOfSeconds:, the display sleeps on its own");
        return;
    }
    ((void (*)(id, SEL, double))objc_msgSend)(backlight, selector, seconds);
    SLLog(@"[power] display held awake for %.1fs (state=%llu)", seconds,
          SLReadUnsigned(backlight, @"backlightState", NULL));
}

/// Calls one of SpringBoard's private one-argument selectors, and turns a refusal into a
/// log line: a selector this tweak guessed wrong must never take SpringBoard down.
static BOOL SLCallWithArgument(id target, NSString *selectorName, long long argument) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:selector]) {
        SLLog(@"[power] %@ is not there", selectorName);
        return NO;
    }
    @try {
        ((void (*)(id, SEL, long long))objc_msgSend)(target, selector, argument);
        SLLog(@"[power] %@(%lld) accepted", selectorName, argument);
        return YES;
    } @catch (NSException *exception) {
        SLLog(@"[power] %@(%lld) threw %@: %@", selectorName, argument,
              exception.name, exception.reason);
        return NO;
    }
}

/// When this tweak last asked the display to sleep. A relight that follows within a second
/// or so is SpringBoard drawing a frame while its own fade finishes; anything later is a
/// wake someone asked for by hand, and this tweak must not press the side button at it.
static CFAbsoluteTime gLastSleepRequest = 0.0;

static CFAbsoluteTime SLLastSleepRequest(void) {
    return gLastSleepRequest;
}

/// Puts the display out the way the side button does: the screen sleeps and the lock
/// screen takes over. A raw call on SBBacklightController's setBacklightState... threw at
/// the state and took SpringBoard into safe mode once, so the fade-out SpringBoard runs
/// for itself from a lock source is asked first, and a raw state only after it.
static void SLPutDisplayToSleep(void) {
    if (SLDeviceIsInACall()) {
        SLLog(@"[power] a call is going on, the display is left to it");
        return;
    }
    id backlight = SLBacklightController();
    BOOL known = NO;
    BOOL screenOn = SLReadBool(backlight, @"screenIsOn", &known);
    unsigned long long state = SLReadUnsigned(backlight, @"backlightState", NULL);
    if (known && !screenOn) {
        SLLog(@"[power] the display is already off (state=%llu)", state);
        return;
    }
    SLLog(@"[power] pressing the side button in software (backlightState=%llu)", state);
    gLastSleepRequest = CFAbsoluteTimeGetCurrent();

    BOOL slept = SLCallWithArgument(backlight, @"_startFadeOutAnimationFromLockSource:", 1);
    if (!slept) {
        slept = SLCallWithArgument(backlight, @"setBacklightState:source:", 4);
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id later = SLBacklightController();
        SLLog(@"[power] after the sleep request: screenOn=%d state=%llu",
              (int)SLReadBool(later, @"screenIsOn", NULL),
              SLReadUnsigned(later, @"backlightState", NULL));
    });
}


#pragma mark - overlay window

@interface SLWindow : UIWindow
@end

@implementation SLWindow
@end

#pragma mark - presenter

@interface SLBannerPresenter ()
- (void)presentWithBundleID:(nullable NSString *)bundleID
                    appName:(nullable NSString *)appName
                      title:(nullable NSString *)title
                       body:(nullable NSString *)body
                     forced:(BOOL)forced;
- (void)teardownBannerByUser:(BOOL)byUser;
- (void)hideBannerForScreenOff;
- (void)beginSleepUnderCard;
- (void)guardDarkAfterCard:(SLDeviceState)state;
- (void)startDarkGuard;
- (void)raiseDarkCurtain;
- (void)lowerDarkCurtain;
- (void)endDarkGuard:(SLDeviceState)state;
- (void)standDownForCallIfNeeded;
@end

@implementation SLBannerPresenter {
    UIWindow *_window;
    SLBannerView *_banner;
    NSString *_bannerKey;
    BOOL _enabled;
    NSTimeInterval _delay;
    // Sampled twice a second: a notification that arrives while the phone is asleep can
    // wake the display before the banner is posted, so the state a moment earlier is
    // the one that tells whether the phone was asleep. The time of the last sample
    // that saw the device asleep is what the check uses, so one awake sample in
    // between (the screen lit by the notification itself) does not lose it.
    CFAbsoluteTime _lastAsleepTime;
    CFAbsoluteTime _wokeTime;
    BOOL _blanked;
    // The card on screen was asked for by a notification that arrived while the phone
    // slept, so the display belongs to the dark state until the card is dismissed.
    BOOL _presentedWhileAsleep;
    // The card timed out and the display was asked to sleep: the card stays up, still
    // black, until the dark has held for a moment, and a relight in that window is put
    // to sleep again while the card still covers whatever SpringBoard put on screen.
    BOOL _sleepingUnderCard;
    CFAbsoluteTime _sleepingSince;
    CFAbsoluteTime _darkSince;
    int _relights;
    // The card hands the display back to the dark, and SpringBoard has been seen to light
    // it once more a few seconds after that: the stretch right after the card leaves is
    // watched, and a display that comes back up on a locked screen is slept again.
    CFAbsoluteTime _guardSince;
    CFAbsoluteTime _guardUntil;
    int _guardRelights;
    // A black sheet laid over the lock screen while the display is handed back to the
    // dark: SpringBoard relights the screen a moment later, and the frame it draws then
    // is this, not the lock screen.
    UIView *_curtain;
    NSTimer *_stateTimer;
}

+ (instancetype)shared {
    static SLBannerPresenter *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[SLBannerPresenter alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _enabled = YES;
        _delay = 6.0;
        [self reloadSettings];

        _lastAsleepTime = 0.0;
        _wokeTime = 0.0;
        _blanked = SLStateIsAsleep(SLReadDeviceState());
        // Timers on SpringBoard's main run loop slow down badly while the display is
        // off, so the state changes come from Darwin notifications, which arrive on
        // time: the screen blanking and the lock state.
        int blankToken = 0;
        notify_register_dispatch("com.apple.springboard.hasBlankedScreen", &blankToken,
                                 dispatch_get_main_queue(), ^(int registrationToken) {
            uint64_t value = 0;
            notify_get_state(registrationToken, &value);
            SLDeviceState state = SLReadDeviceState();
            BOOL asleep = SLStateIsAsleep(state);
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (asleep) {
                _lastAsleepTime = now;
                _blanked = YES;
            } else if (_blanked) {
                //A wake: a notification, Face ID or the user, a moment before the
                // banner is posted, is taken as sleep for a short while.
                _blanked = NO;
                _wokeTime = now;
            }
            if (!state.screenOn) {
                // Somebody put the phone to sleep while the card was up.
                [self hideBannerForScreenOff];
            }
            [self followSleepUnderCard:state];
            SLLog(@"[state] blankedScreen=%llu asleep=%d screenOn=%d", value, (int)asleep, state.screenOn);
        });
        int lockToken = 0;
        notify_register_dispatch("com.apple.springboard.lockstate", &lockToken,
                                 dispatch_get_main_queue(), ^(int registrationToken) {
            uint64_t value = 0;
            notify_get_state(registrationToken, &value);
            SLDeviceState state = SLReadDeviceState();
            BOOL asleep = SLStateIsAsleep(state);
            if (asleep) {
                _lastAsleepTime = CFAbsoluteTimeGetCurrent();
            }
            SLLog(@"[state] lockstate=%llu asleep=%d", value, (int)asleep);
        });

        _stateTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
            (void)timer;
            SLDeviceState state = SLReadDeviceState();
            if (SLStateIsAsleep(state)) {
                _lastAsleepTime = CFAbsoluteTimeGetCurrent();
            }
            [self followSleepUnderCard:state];
            [self guardDarkAfterCard:state];
            [self standDownForCallIfNeeded];
        }];

        __weak typeof(self) weakSelf = self;
        int token = 0;
        notify_register_dispatch(SL_PREFS_NOTE, &token, dispatch_get_main_queue(), ^(int registrationToken) {
            (void)registrationToken;
            SLBannerPresenter *strongSelf = weakSelf;
            [strongSelf reloadSettings];
            SLLog(@"[prefs] reloaded, enabled=%d delay=%.1f",
                  strongSelf->_enabled, strongSelf->_delay);
        });
        int testToken = 0;
        notify_register_dispatch(SL_TEST_NOTE, &testToken, dispatch_get_main_queue(), ^(int registrationToken) {
            (void)registrationToken;
            SLLog(@"[prefs] test banner requested");
            [weakSelf presentTestBanner];
        });

        // Debug aid (debug builds only): while this file exists, a sample banner is
        // shown, so the card can be checked without a real notification. Touch
        // /private/var/tmp/shortlookReborn.test and wait a few seconds.
#if SL_DEBUG_TRIGGER
        [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer *timer) {
            (void)timer;
            NSFileManager *manager = [NSFileManager defaultManager];

            // .power asks for the display to be slept the way the card's own timeout does,
            // so that path can be checked without waiting for a real notification.
            NSString *power = @"/private/var/tmp/shortlookReborn.power";
            if ([manager fileExistsAtPath:power]) {
                [manager removeItemAtPath:power error:NULL];
                SLLog(@"[debug] power check requested");
                SLPutDisplayToSleep();
                return;
            }

            // Bug checks: .test forces a card (layout), .gate goes through the same
            // checks a real notification does (sleep state, enabled).
            NSString *gate = @"/private/var/tmp/shortlookReborn.gate";
            if ([manager fileExistsAtPath:gate]) {
                [manager removeItemAtPath:gate error:NULL];
                SLLog(@"[debug] gate check requested");
                [weakSelf presentWithBundleID:@"com.apple.MobileSMS"
                                      appName:@"信息"
                                        title:@"Alex"
                                         body:@"今晚一起吃饭吗？我在楼下等你。"
                                       forced:NO];
                return;
            }

            // .wake lights the display the way a notification does, then shows the card
            // through the same sleep checks a notification goes through, so the whole
            // wake -> card -> sleep cycle runs without a notification sent to the phone.
            NSString *wake = @"/private/var/tmp/shortlookReborn.wake";
            if ([manager fileExistsAtPath:wake]) {
                [manager removeItemAtPath:wake error:NULL];
                SLLog(@"[debug] wake check requested");
                SLCallWithArgument(SLBacklightController(), @"turnOnScreenFullyWithBacklightSource:", 1);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    SLBannerPresenter *strongSelf = weakSelf;
                    [strongSelf presentWithBundleID:@"com.apple.MobileSMS"
                                            appName:@"信息"
                                              title:@"Alex"
                                               body:@"今晚一起吃饭吗？我在楼下等你。"
                                             forced:NO];
                });
                return;
            }

            NSString *trigger = @"/private/var/tmp/shortlookReborn.test";
            if (![manager fileExistsAtPath:trigger]) {
                return;
            }
            [manager removeItemAtPath:trigger error:NULL];
            SLLog(@"[debug] trigger file found, showing a sample banner");
            [weakSelf presentTestBanner];
        }];
#endif
    }
    return self;
}

- (void)reloadSettings {
    _enabled = SLPrefBool(@"enabled", YES);
    double delay = SLPrefDouble(@"dismissDelay", 6.0);
    if (delay > 0.0 && delay <= 1.0) {
        delay = 2.0 + delay * 8.0;
    }
    _delay = MIN(10.0, MAX(2.0, round(delay)));
}

- (BOOL)isEnabled {
    return _enabled;
}

- (void)presentTestBanner {
    [self presentWithBundleID:@"com.apple.MobileSMS"
                      appName:@"信息"
                        title:@"Alex"
                         body:@"今晚一起吃饭吗？我在楼下等你。"
                      forced:YES];
}

- (void)presentWithBundleID:(NSString *)bundleID
                    appName:(NSString *)appName
                      title:(NSString *)title
                       body:(NSString *)body {
    [self presentWithBundleID:bundleID appName:appName title:title body:body forced:NO];
}

- (void)presentWithBundleID:(NSString *)bundleID
                    appName:(NSString *)appName
                      title:(NSString *)title
                       body:(NSString *)body
                     forced:(BOOL)forced {
    if (!forced && !_enabled) {
        SLLog(@"[banner] skipped, disabled");
        return;
    }
    // A call is the system's own screen to draw: a card over it hides the caller, and the
    // card's own end would press the side button at a ringtone.
    NSString *callKey = [bundleID lowercaseString] ?: @"";
    if (!forced && (SLDeviceIsInACall() || [callKey containsString:@"incomingcall"] ||
                    [callKey containsString:@"callservices"])) {
        SLLog(@"[banner] skipped, a call is going on (%@)", bundleID);
        return;
    }
    BOOL fromSleep = NO;
    if (!forced) {
        SLDeviceState state = SLReadDeviceState();
        BOOL asleepNow = SLStateIsAsleep(state);
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        CFAbsoluteTime age = _lastAsleepTime > 0.0 ? now - _lastAsleepTime : 999.0;
        CFAbsoluteTime wakeAge = _wokeTime > 0.0 ? now - _wokeTime : 999.0;
        // Generous window: the notification's own screen wake, and SpringBoard's
        // pipeline, can both come seconds before the banner is posted here.
        BOOL asleepRecently = age < 8.0;
        BOOL wokeRecently = wakeAge < 12.0;
        SLLogDeviceState(asleepNow ? @"asleep now" : (asleepRecently ? @"awake now, asleep a moment ago" : (wokeRecently ? @"awake now, woke a moment ago" : @"awake")), state);
        if (!asleepNow && !asleepRecently && !wokeRecently) {
            SLLog(@"[banner] skipped, screen in use (last asleep %.1fs ago)", age);
            return;
        }
        if (!asleepNow) {
            SLLog(@"[banner] screen lit %.1fs after waking, treating as asleep",
                  asleepRecently ? age : wakeAge);
        }
        fromSleep = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_sleepingUnderCard = NO;
        self->_presentedWhileAsleep = fromSleep;
        [self showBannerForBundle:bundleID appName:appName title:title body:body];
    });
}

/// The cover sheet window is the lock screen itself. A card drawn inside it is part of
/// the very first frame the display draws when a notification lights it, so the lock
/// screen and its own banner are never seen before the card.
static UIWindow *SLCoverSheetWindow(void) {
    for (UIScene *sceneObject in [UIApplication sharedApplication].connectedScenes) {
        if (![sceneObject isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)sceneObject).windows) {
            NSString *name = NSStringFromClass([window class]);
            if ([name isEqualToString:@"SBCoverSheetWindow"]) {
                return window;
            }
        }
    }
    return nil;
}

/// The lock screen may live in a scene of its own while SpringBoard's other windows
/// stay in another, and a window drawn in a scene that is not the one on the display
/// never shows up. So every connected scene is inspected: the one holding SpringBoard's
/// own screen windows wins (the cover sheet and the home screen are its), and that
/// scene's highest level tells where our own window has to sit.
static BOOL SLSceneHasWindowClass(UIWindowScene *scene, NSArray<NSString *> *wanted) {
    for (UIWindow *window in scene.windows) {
        NSString *name = NSStringFromClass([window class]);
        if ([wanted containsObject:name]) {
            return YES;
        }
    }
    return NO;
}

- (UIWindowScene *)targetSceneTopLevel:(CGFloat *)outTopLevel {
    NSArray<NSString *> *springBoardWindows = @[@"SBCoverSheetWindow", @"SBHomeScreenWindow",
                                                @"SBMainSwitcherWindow", @"SBStatusBarWindow"];
    UIWindowScene *best = nil;
    UIWindowScene *fallback = nil;

    for (UIScene *sceneObject in [UIApplication sharedApplication].connectedScenes) {
        if (![sceneObject isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        UIWindowScene *scene = (UIWindowScene *)sceneObject;
        if (SLSceneHasWindowClass(scene, springBoardWindows)) {
            best = scene;
            fallback = scene;
            break;
        }
        if (!fallback && [scene.session.role isEqualToString:@"UIWindowSceneSessionRoleApplication"]) {
            fallback = scene;
        }
    }
    if (!best) {
        best = fallback;
    }
    CGFloat level = 10000.0;
    if (best) {
        CGFloat topLevel = -CGFLOAT_MAX;
        for (UIWindow *window in best.windows) {
            if (window.hidden || window.alpha < 0.05) {
                continue;
            }
            if (window.windowLevel > topLevel) {
                topLevel = window.windowLevel;
            }
        }
        if (topLevel != -CGFLOAT_MAX) {
            level = MAX(level, topLevel + 1.0);
        }
    }
    if (outTopLevel) {
        *outTopLevel = level;
    }
    SLLog(@"[scene] picked %@ role=%@ level=%.0f",
          NSStringFromClass([best class]),
          best.session.role ?: @"(none)",
          level);
    return best;
}

- (void)showBannerForBundle:(NSString *)bundleID
                    appName:(NSString *)appName
                      title:(NSString *)title
                       body:(NSString *)body {
    CGFloat topLevel = 0.0;
    UIWindowScene *scene = [self targetSceneTopLevel:&topLevel];
    if (!scene) {
        SLLog(@"[banner] no window scene");
        return;
    }
    // A new card takes the display over from whatever the last one left behind.
    _guardUntil = 0.0;
    [self lowerDarkCurtain];
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", bundleID ?: @"", title ?: @"", body ?: @""];
    if (_banner && [_bannerKey isEqualToString:key]) {
        SLLog(@"[banner] duplicate ignored, the same card is up");
        return;
    }
    _bannerKey = [key copy];
    CGFloat level = MAX(10000.0, topLevel + 1.0);

    // The lock screen window is the host whenever it is there: the card becomes part of
    // the lock screen's own content, so it is drawn in the first frame the display
    // lights up for the notification instead of a moment after it.
    UIWindow *coverSheet = SLCoverSheetWindow();
    if (coverSheet) {
        if (_window) {
            _window.hidden = YES;
            _window = nil;
        }
    } else if (!_window || _window.windowScene != scene) {
        _window.hidden = YES;
        _window = nil;
        SLWindow *window = [[SLWindow alloc] initWithWindowScene:scene];
        window.frame = scene.coordinateSpace.bounds;
        window.backgroundColor = [UIColor clearColor];
        window.windowLevel = level;
        _window = window;
    }
    if (_window) {
        _window.windowLevel = level;
    }

    [_banner removeFromSuperview];
    _banner = nil;
    if (_window) {
        _window.hidden = YES;
    }

    UIImage *icon = SLIconForBundle(bundleID);
    NSString *name = appName.length ? appName : SLAppNameForBundle(bundleID);

    __weak typeof(self) weakSelf = self;
    SLBannerView *banner = [[SLBannerView alloc] initWithAppName:name
                                                          title:title
                                                           body:body
                                                          image:icon];
    // The card can be posted while the display is still off, a moment before the
    // notification's own wake lights it up: hold it for the full delay counted from
    // the moment the screen is on, so the card is never only a flash.
    SLDeviceState presentState = SLReadDeviceState();
    NSTimeInterval hold = _delay + (presentState.screenOn ? 0.0 : 2.0);
    // A card in the dark ends with the display: the side button is pressed a moment
    // before its delay is over, the card stays whole over the black that follows, and the
    // state machine takes it down once the dark holds. Its own timer is only a net far
    // behind that, so the card is never faded out over a lit lock screen.
    banner.dismissDelay = _presentedWhileAsleep ? hold + 5.0 : hold;
    banner.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    banner.onDismiss = ^(BOOL byUser) {
        [weakSelf teardownBannerByUser:byUser];
    };
    if (coverSheet) {
        banner.frame = coverSheet.bounds;
        [coverSheet addSubview:banner];
        [coverSheet bringSubviewToFront:banner];
    } else {
        banner.frame = _window.bounds;
        [_window addSubview:banner];
        _window.hidden = NO;
        // Setting the level again after unhiding re-inserts the window in its scene,
        // which keeps it above a lock screen window that appeared in the meantime.
        _window.windowLevel = level;
    }
    _banner = banner;
    // A card asked for by a notification that arrived while the phone slept belongs to
    // the dark state: no entrance animation, so the card is complete in the first frame
    // the wake draws and nothing of the lock screen is seen before it. The display is
    // then held lit for the whole delay, since SpringBoard blanks it again long before a
    // long card is over.
    if (_presentedWhileAsleep) {
        [banner showImmediately];
        SLKeepDisplayAwake(hold);
        // A tenth of a second before the card would go, the display takes the side
        // button the way it would take the user's: the lock screen never gets a frame
        // between the card and the dark.
        __weak typeof(self) weakSleep = self;
        __weak SLBannerView *weakBanner = banner;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(MAX(0.2, hold - 0.1) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            SLBannerPresenter *strongSelf = weakSleep;
            // Only for this card: a card that replaced this one has its own timer, and a
            // leftover one here would sleep the display in the middle of that card.
            if (strongSelf && weakBanner && strongSelf->_banner == weakBanner &&
                strongSelf->_presentedWhileAsleep && !strongSelf->_sleepingUnderCard) {
                [strongSelf beginSleepUnderCard];
            }
        });
    } else {
        [banner showAnimated];
    }

    SLLog(@"[banner] presented app=%@ bundle=%@ title=%@ body=%@ icon=%dx%d delay=%.1f hold=%.1f",
          name, bundleID, title, body,
          (int)icon.size.width, (int)icon.size.height, _delay, hold);
    if (coverSheet) {
        SLLog(@"[banner] hosted on SBCoverSheetWindow level=%.0f frame=%dx%d banner=%dx%d",
              coverSheet.windowLevel, (int)coverSheet.bounds.size.width,
              (int)coverSheet.bounds.size.height,
              (int)banner.bounds.size.width, (int)banner.bounds.size.height);
    } else {
        SLLog(@"[banner] window scene=%@ hidden=%d level=%.0f alpha=%.2f screen=%@ banner=%dx%d",
              _window.windowScene.session.role ?: @"(none)", _window.hidden, _window.windowLevel,
              _window.alpha, _window.screen ? @"yes" : @"nil",
              (int)banner.bounds.size.width, (int)banner.bounds.size.height);
    }

#if SL_DEBUG_TRIGGER
    // Debug builds only, and only with the dump file present: whatever else SpringBoard
    // put on the screen for this notification shows up here by window class and level,
    // scene by scene, so a card that is drawn but not seen can be explained.
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/private/var/tmp/shortlookReborn.dump"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            for (UIScene *sceneObject in [UIApplication sharedApplication].connectedScenes) {
                if (![sceneObject isKindOfClass:[UIWindowScene class]]) {
                    continue;
                }
                UIWindowScene *dumpScene = (UIWindowScene *)sceneObject;
                SLLog(@"[scene] %@ role=%@ state=%ld windows=%lu",
                      NSStringFromClass([dumpScene class]),
                      dumpScene.session.role ?: @"(none)",
                      (long)dumpScene.activationState,
                      (unsigned long)dumpScene.windows.count);
                for (UIWindow *window in dumpScene.windows) {
                    SLLog(@"[window]   %@ level=%.0f hidden=%d alpha=%.2f key=%d %@",
                          NSStringFromClass([window class]), window.windowLevel, window.hidden,
                          window.alpha, (int)window.isKeyWindow, NSStringFromCGRect(window.frame));
                }
            }
        });
    }
#endif
}

- (void)teardownBannerByUser:(BOOL)byUser {
    // The display is already fading out under the card: the card goes with the dark, and
    // the state machine takes it down once the dark holds. Nothing here sleeps or lights
    // anything, and a tap just drops the card.
    if (_sleepingUnderCard) {
        if (byUser) {
            SLLog(@"[banner] tapped while the display was sleeping, the card is taken down");
            [self removeCard];
        }
        return;
    }
    // A card whose time ran out hands the phone back to the dark it came from. The fade
    // starts with the card still covering the lock screen, and the card goes only once
    // the dark has held: taken down any earlier, the lock screen is lit for the fade
    // itself, and SpringBoard relights the screen a moment after it blanks.
    BOOL fadeFirst = _presentedWhileAsleep && !byUser;
    _presentedWhileAsleep = NO;
    if (fadeFirst && _banner) {
        SLLog(@"[banner] fading the display out under the card");
        _sleepingUnderCard = YES;
        _sleepingSince = CFAbsoluteTimeGetCurrent();
        _darkSince = 0.0;
        _relights = 0;
        SLPutDisplayToSleep();
        return;
    }
    [self removeCard];
}

/// Presses the side button in software for a card whose delay is nearly over: the display
/// fades out while the card still covers it, so the lock screen is never seen.
- (void)beginSleepUnderCard {
    if (_sleepingUnderCard) {
        return;
    }
    if (SLDeviceIsInACall()) {
        SLLog(@"[banner] a call is going on, the card goes without touching the display");
        [self removeCard];
        [self lowerDarkCurtain];
        return;
    }
    SLLog(@"[banner] the delay is nearly over, sleeping the display before the card goes");
    _sleepingUnderCard = YES;
    _sleepingSince = CFAbsoluteTimeGetCurrent();
    _darkSince = 0.0;
    _relights = 0;
    SLPutDisplayToSleep();
}

/// Watches the display for a few seconds after a card handed it back to the dark.
/// SpringBoard has been seen to light it once more while its own fade finishes, and the
/// frame it draws then is the sheet's; that one relight, and one only, is put back to
/// sleep. Anything later is a wake the user asked for — a tap on the dark screen — and
/// their lock screen is theirs: the watch lets go there instead of pressing the side
/// button at them again and again.
- (void)guardDarkAfterCard:(SLDeviceState)state {
    if (_guardUntil <= 0.0) {
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now >= _guardUntil) {
        [self endDarkGuard:state];
        return;
    }
    // The user unlocked the phone: the dark is theirs to leave.
    if (!SLStateIsLocked(state)) {
        SLLog(@"[banner] the phone was unlocked, the watch ends");
        _guardUntil = 0.0;
        [self lowerDarkCurtain];
        return;
    }
    if (!state.screenOn) {
        return;
    }
    NSTimeInterval sinceSleep = now - SLLastSleepRequest();
    if (sinceSleep <= 1.5 && _guardRelights < 1) {
        _guardRelights++;
        SLLog(@"[power] the display lit up %.2fs after the sleep, the fade racing it: sleeping it once more",
              sinceSleep);
        SLPutDisplayToSleep();
        return;
    }
    SLLog(@"[power] the display came back %.1fs after the card left, a wake asked for: leaving it alone",
          now - _guardSince);
    _guardUntil = 0.0;
    [self lowerDarkCurtain];
}

- (void)startDarkGuard {
    _guardSince = CFAbsoluteTimeGetCurrent();
    _guardUntil = _guardSince + 7.0;
    // One extra side-button press for the whole end of a card, shared with the stretch
    // under the card: a display that keeps coming back is the user's, not SpringBoard's.
    _guardRelights = _relights;
    [self raiseDarkCurtain];
}

- (void)raiseDarkCurtain {
    UIView *host = SLCoverSheetWindow();
    if (!host) {
        return;
    }
    if (!_curtain || _curtain.superview != host) {
        [_curtain removeFromSuperview];
        UIView *curtain = [[UIView alloc] initWithFrame:host.bounds];
        curtain.backgroundColor = [UIColor blackColor];
        curtain.userInteractionEnabled = NO;
        curtain.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _curtain = curtain;
        [host addSubview:curtain];
    }
    [host bringSubviewToFront:_curtain];
    SLLog(@"[banner] a black sheet up over the lock screen while the display settles");
}

- (void)lowerDarkCurtain {
    if (!_curtain) {
        return;
    }
    [_curtain removeFromSuperview];
    _curtain = nil;
    SLLog(@"[banner] the black sheet is taken down");
}

/// A call is ringing or being talked on: the card and the black sheet would cover the call
/// screen, and the card's end would press the side button into the ringtone. Both go at
/// once, and the display is left as the call wants it.
- (void)standDownForCallIfNeeded {
    if (!SLDeviceIsInACall()) {
        return;
    }
    if (!_banner && !_curtain && _guardUntil <= 0.0 && !_sleepingUnderCard &&
        !_presentedWhileAsleep) {
        return;
    }
    SLLog(@"[banner] a call is going on, standing the card down");
    _guardUntil = 0.0;
    _sleepingUnderCard = NO;
    _presentedWhileAsleep = NO;
    [self removeCard];
    [self lowerDarkCurtain];
}

/// Ends the watch once its seconds are over. A display still lit at that point has been lit
/// for the whole watch, which means the user woke it and this tweak already stopped
/// arguing: it is left lit, and the sheet comes off so the lock screen they asked for is
/// what they see.
- (void)endDarkGuard:(SLDeviceState)state {
    _guardUntil = 0.0;
    if (state.screenOn) {
        SLLog(@"[power] the watch ends with the display lit, leaving it to the user");
    }
    [self lowerDarkCurtain];
}

/// Keeps the card up while the display goes dark beneath it, and sleeps it again when
/// SpringBoard relights the screen the moment it blanked (the lock screen would otherwise
/// flash between the card and the dark). Gives up after a few attempts or a few seconds,
/// so a wake the user asked for is never fought for long.
- (void)followSleepUnderCard:(SLDeviceState)state {
    if (!_sleepingUnderCard) {
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSTimeInterval elapsed = now - _sleepingSince;
    if (elapsed > 5.0) {
        SLLog(@"[banner] card removed, the sleep took %.1fs", elapsed);
        [self startDarkGuard];
        [self removeCard];
        return;
    }
    if (state.screenOn) {
        if (_darkSince <= 0.0) {
            return;
        }
        _darkSince = 0.0;
        NSTimeInterval sinceSleep = now - SLLastSleepRequest();
        if (sinceSleep > 1.5 || _relights >= 1) {
            // Long after this tweak's fade, or one relight too many: that is the user
            // waking the phone, not SpringBoard finishing its own. The card goes and the
            // display is left lit with the lock screen the wake was for.
            SLLog(@"[banner] the display came back %.1fs after the fade, taking the card off",
                  elapsed);
            [self removeCard];
            return;
        }
        _relights++;
        SLLog(@"[power] the display lit up again %.1fs after the fade, sleeping it again",
              elapsed);
        SLPutDisplayToSleep();
        return;
    }
    if (_darkSince <= 0.0) {
        _darkSince = now;
        return;
    }
    // A short stretch of dark means the fade held: the card can go without being seen.
    if (now - _darkSince >= 1.0) {
        SLLog(@"[banner] card removed, the dark held");
        [self startDarkGuard];
        [self removeCard];
    }
}

/// Takes the card down and says why it went. Nothing here touches the backlight.
- (void)removeCard {
    [_banner removeFromSuperview];
    _banner = nil;
    _bannerKey = nil;
    _window.hidden = YES;
    _sleepingUnderCard = NO;
    _presentedWhileAsleep = NO;
    SLLog(@"[banner] dismissed");
}

/// The display went off underneath the card: drop it without touching the backlight.
- (void)hideBannerForScreenOff {
    if (!_banner) {
        return;
    }
    if (_sleepingUnderCard) {
        SLLog(@"[banner] the screen went off under the card, keeping it while the dark holds");
        return;
    }
    [_banner removeFromSuperview];
    _banner = nil;
    _bannerKey = nil;
    _window.hidden = YES;
    _presentedWhileAsleep = NO;
    SLLog(@"[banner] removed, the screen went off");
}

@end
