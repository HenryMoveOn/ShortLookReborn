#import <UIKit/UIKit.h>

#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#include <stdlib.h>
#include <dlfcn.h>

#import "ShortLookCard.h"

typedef void (*SLHookMessageExFunction)(Class cls, SEL sel, IMP imp, IMP *result);

static SLHookMessageExFunction SLHookMessageExPointer(void) {
    static SLHookMessageExFunction function;
    static BOOL looked;
    if (!looked) {
        looked = YES;
        function = (SLHookMessageExFunction)dlsym(RTLD_DEFAULT, "MSHookMessageEx");
        if (!function) {
            function = (SLHookMessageExFunction)dlsym(RTLD_DEFAULT, "MSHookMessageEx2");
        }
    }
    return function;
}

#pragma mark - hook bookkeeping

typedef struct {
    Class cls;
    SEL selector;
    IMP original;
} SLHookEntry;

static SLHookEntry gHooks[96];
static int gHookCount;

// Nested delivery calls are legitimate; a hook that hands itself back as "original" is
// not. The depth cap turns a runaway recursion into one skipped call instead of the
// stack overflow that took SpringBoard down in a loop.
#define SL_HOOK_DEPTH_LIMIT 8
static _Thread_local int gHookDepth;

static void SLHook1(id self, SEL selector, id arg1);
static void SLHook2(id self, SEL selector, id arg1, id arg2);
static void SLHook3(id self, SEL selector, id arg1, id arg2, id arg3);
static void SLHook4(id self, SEL selector, id arg1, id arg2, id arg3, id arg4);

// A hook is always installed on the class that really implements the selector, so the
// table holds exactly one entry per (class, selector). The original is looked up on the
// class the message was sent to and its superclasses, most derived first; there is no
// lookup by selector alone, which used to hand back an IMP belonging to another class.
static IMP SLOriginalIMP(id self, SEL selector) {
    Class cursor = self ? object_getClass(self) : Nil;
    for (; cursor; cursor = class_getSuperclass(cursor)) {
        for (int index = 0; index < gHookCount; index++) {
            if (gHooks[index].selector == selector && gHooks[index].cls == cursor) {
                return gHooks[index].original;
            }
        }
    }
    return NULL;
}

static BOOL SLIMPIsOneOfOurHooks(IMP imp) {
    return imp == (IMP)SLHook1 || imp == (IMP)SLHook2 ||
           imp == (IMP)SLHook3 || imp == (IMP)SLHook4;
}

#pragma mark - notification request reading

static id SLObjectForSelector(id object, NSString *selectorName) {
    if (!object) {
        return nil;
    }
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) {
        return nil;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    @try {
        return [object performSelector:selector];
    } @catch (__unused NSException *exception) {
        return nil;
    }
#pragma clang diagnostic pop
}

static NSString *SLStringForSelector(id object, NSString *selectorName) {
    id value = SLObjectForSelector(object, selectorName);
    if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) {
        return value;
    }
    return nil;
}

static BOOL SLObjectLooksLikeRequest(id object) {
    if (!object || ![object isKindOfClass:[NSObject class]]) {
        return NO;
    }
    NSString *className = NSStringFromClass(object_getClass(object));
    if ([className containsString:@"NotificationRequest"]) {
        return YES;
    }
    return [object respondsToSelector:NSSelectorFromString(@"notificationIdentifier")] &&
           [object respondsToSelector:NSSelectorFromString(@"content")];
}

#pragma mark - presentation

static void SLPresentForRequest(id request) {
    NSString *identifier = SLStringForSelector(request, @"notificationIdentifier")
        ?: [NSString stringWithFormat:@"%p", request];
    static NSString *lastKey;
    static NSTimeInterval lastTime;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (lastKey && [lastKey isEqualToString:identifier] && (now - lastTime) < 2.0) {
        return;
    }
    lastKey = [identifier copy];
    lastTime = now;

    id content = SLObjectForSelector(request, @"content");

    NSString *bundleID = SLStringForSelector(request, @"bundleIdentifier")
        ?: SLStringForSelector(request, @"sectionIdentifier")
        ?: SLStringForSelector(request, @"topLevelSectionIdentifier")
        ?: SLStringForSelector(request, @"sourceIdentifier")
        ?: SLStringForSelector(content, @"bundleIdentifier");

    NSString *title = SLStringForSelector(content, @"title")
        ?: SLStringForSelector(request, @"title")
        ?: SLStringForSelector(content, @"subtitle")
        ?: SLStringForSelector(request, @"subtitle");
    NSString *body = SLStringForSelector(content, @"message")
        ?: SLStringForSelector(content, @"body")
        ?: SLStringForSelector(request, @"message")
        ?: SLStringForSelector(request, @"body");
    NSString *appName = SLStringForSelector(request, @"appName");

    if (title.length == 0 && body.length == 0) {
        SLLog(@"[hook] request without text, ignored (bundle=%@)", bundleID);
        return;
    }
    SLLog(@"[hook] presenting %@ / %@", bundleID, title);
    [[SLBannerPresenter shared] presentWithBundleID:bundleID appName:appName title:title body:body];
}

static void SLHandleHookCall(id self, SEL selector, int count, id __unsafe_unretained *arguments) {
    static int callCount;
    if (callCount < 150) {
        callCount++;
        SLLog(@"[hook] call %@ %@ argc=%d", NSStringFromClass(object_getClass(self)),
              NSStringFromSelector(selector), count);
    }
    (void)self;
    for (int index = 0; index < count; index++) {
        if (SLObjectLooksLikeRequest(arguments[index])) {
            id request = arguments[index];
            dispatch_async(dispatch_get_main_queue(), ^{
                SLPresentForRequest(request);
            });
            return;
        }
    }
}

static void SLHook1(id self, SEL selector, id arg1) {
    if (gHookDepth >= SL_HOOK_DEPTH_LIMIT) {
        SLLog(@"[hook] depth limit at %@", NSStringFromSelector(selector));
        return;
    }
    id __unsafe_unretained arguments[1] = {arg1};
    IMP original = SLOriginalIMP(self, selector);
    gHookDepth++;
    @try {
        if (original && !SLIMPIsOneOfOurHooks(original)) {
            ((void (*)(id, SEL, id))original)(self, selector, arg1);
        } else {
            SLLog(@"[hook] no original for %@", NSStringFromSelector(selector));
        }
    } @finally {
        gHookDepth--;
    }
    SLHandleHookCall(self, selector, 1, arguments);
}

static void SLHook2(id self, SEL selector, id arg1, id arg2) {
    if (gHookDepth >= SL_HOOK_DEPTH_LIMIT) {
        SLLog(@"[hook] depth limit at %@", NSStringFromSelector(selector));
        return;
    }
    id __unsafe_unretained arguments[2] = {arg1, arg2};
    IMP original = SLOriginalIMP(self, selector);
    gHookDepth++;
    @try {
        if (original && !SLIMPIsOneOfOurHooks(original)) {
            ((void (*)(id, SEL, id, id))original)(self, selector, arg1, arg2);
        } else {
            SLLog(@"[hook] no original for %@", NSStringFromSelector(selector));
        }
    } @finally {
        gHookDepth--;
    }
    SLHandleHookCall(self, selector, 2, arguments);
}

static void SLHook3(id self, SEL selector, id arg1, id arg2, id arg3) {
    if (gHookDepth >= SL_HOOK_DEPTH_LIMIT) {
        SLLog(@"[hook] depth limit at %@", NSStringFromSelector(selector));
        return;
    }
    id __unsafe_unretained arguments[3] = {arg1, arg2, arg3};
    IMP original = SLOriginalIMP(self, selector);
    gHookDepth++;
    @try {
        if (original && !SLIMPIsOneOfOurHooks(original)) {
            ((void (*)(id, SEL, id, id, id))original)(self, selector, arg1, arg2, arg3);
        } else {
            SLLog(@"[hook] no original for %@", NSStringFromSelector(selector));
        }
    } @finally {
        gHookDepth--;
    }
    SLHandleHookCall(self, selector, 3, arguments);
}

static void SLHook4(id self, SEL selector, id arg1, id arg2, id arg3, id arg4) {
    if (gHookDepth >= SL_HOOK_DEPTH_LIMIT) {
        SLLog(@"[hook] depth limit at %@", NSStringFromSelector(selector));
        return;
    }
    id __unsafe_unretained arguments[4] = {arg1, arg2, arg3, arg4};
    IMP original = SLOriginalIMP(self, selector);
    gHookDepth++;
    @try {
        if (original && !SLIMPIsOneOfOurHooks(original)) {
            ((void (*)(id, SEL, id, id, id, id))original)(self, selector, arg1, arg2, arg3, arg4);
        } else {
            SLLog(@"[hook] no original for %@", NSStringFromSelector(selector));
        }
    } @finally {
        gHookDepth--;
    }
    SLHandleHookCall(self, selector, 4, arguments);
}

static IMP SLHookFunctionForArgumentCount(int count) {
    switch (count) {
        case 1: return (IMP)SLHook1;
        case 2: return (IMP)SLHook2;
        case 3: return (IMP)SLHook3;
        case 4: return (IMP)SLHook4;
        default: return NULL;
    }
}

#pragma mark - discovery

// Only the two selectors that are known to carry a notification request on the lock
// screen. Hooking by verb ("insert", "clear", "remove") was what let a preload helper
// get the trampoline installed twice on one inheritance chain.
static BOOL SLSelectorLooksPresentational(NSString *selectorName) {
    static NSSet<NSString *> *wanted;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        wanted = [NSSet setWithArray:@[@"postNotificationRequest:",
                                       @"presentModalBannerAndExpandForNotificationRequest:"]];
    });
    return [wanted containsObject:selectorName];
}

/// Number of trailing object arguments, or -1 when the method is not a void method
/// taking only objects (which is what the generic trampolines can replay safely).
static int SLObjectArgumentCount(Method method) {
    const char *types = method_getTypeEncoding(method);
    if (!types) {
        return -1;
    }
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:types];
    if (!signature) {
        return -1;
    }
    if (strcmp(signature.methodReturnType, "v") != 0) {
        return -1;
    }
    NSUInteger total = signature.numberOfArguments;
    if (total < 3 || total > 6) {
        return -1;
    }
    for (NSUInteger index = 2; index < total; index++) {
        const char *type = [signature getArgumentTypeAtIndex:index];
        if (!type || type[0] != '@' || type[1] != '\0') {
            return -1;
        }
    }
    return (int)(total - 2);
}

// The class that really implements the selector, which is the one to hook: hooking a
// subclass that merely inherits it makes MSHookMessageEx hand back the superclass's
// (already hooked) IMP as "original", and that IMP is our own trampoline.
static Class SLImplementingClass(Class target, SEL selector) {
    for (Class cursor = target; cursor; cursor = class_getSuperclass(cursor)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cursor, &count);
        BOOL found = NO;
        for (unsigned int index = 0; methods && index < count; index++) {
            if (method_getName(methods[index]) == selector) {
                found = YES;
                break;
            }
        }
        if (methods) {
            free(methods);
        }
        if (found) {
            return cursor;
        }
    }
    return Nil;
}

static BOOL SLSelectorHooked(Class cls, SEL selector) {
    for (int index = 0; index < gHookCount; index++) {
        if (gHooks[index].cls == cls && gHooks[index].selector == selector) {
            return YES;
        }
    }
    return NO;
}

static void SLInstallHooks(void) {
    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);
    if (!classes) {
        SLLog(@"[hook] no class list");
        return;
    }

    NSMutableArray<NSArray *> *candidates = [NSMutableArray array];
    for (unsigned int index = 0; index < classCount; index++) {
        const char *rawName = class_getName(classes[index]);
        if (!rawName) {
            continue;
        }
        NSString *name = @(rawName);
        int priority = 99;
        if ([name containsString:@"NotificationBannerDestination"]) {
            priority = 0;
        } else if ([name containsString:@"BannerDestination"]) {
            priority = 1;
        } else if ([name containsString:@"NotificationDestination"]) {
            priority = 2;
        } else if ([name containsString:@"BannerManager"]) {
            priority = 3;
        }
        if (priority == 99) {
            continue;
        }
        [candidates addObject:@[@(priority), name]];
    }
    free(classes);

    [candidates sortUsingComparator:^NSComparisonResult(NSArray *left, NSArray *right) {
        return [left[0] compare:right[0]];
    }];
    NSMutableString *summary = [NSMutableString string];
    for (NSArray *candidate in candidates) {
        [summary appendFormat:@"%@(%@) ", candidate[1], candidate[0]];
    }
    SLLog(@"[hook] candidates: %@", summary);

    SLHookMessageExFunction hookMessageEx = SLHookMessageExPointer();
    if (!hookMessageEx) {
        SLLog(@"[hook] MSHookMessageEx unavailable");
        return;
    }

    for (NSArray *candidate in candidates) {
        Class target = NSClassFromString(candidate[1]);
        if (!target) {
            continue;
        }

        NSMutableArray<NSString *> *names = [NSMutableArray array];
        Class cursor = target;
        for (int depth = 0; cursor && depth < 4; depth++) {
            unsigned int methodCount = 0;
            Method *methods = class_copyMethodList(cursor, &methodCount);
            for (unsigned int index = 0; methods && index < methodCount; index++) {
                NSString *selectorName = NSStringFromSelector(method_getName(methods[index]));
                if (!SLSelectorLooksPresentational(selectorName)) {
                    continue;
                }
                if (![names containsObject:selectorName]) {
                    [names addObject:selectorName];
                }
            }
            if (methods) {
                free(methods);
            }
            cursor = class_getSuperclass(cursor);
        }
        if (names.count == 0) {
            continue;
        }
        [names sortUsingComparator:^NSComparisonResult(NSString *left, NSString *right) {
            BOOL leftExact = [left isEqualToString:@"postNotificationRequest:"];
            BOOL rightExact = [right isEqualToString:@"postNotificationRequest:"];
            if (leftExact != rightExact) {
                return leftExact ? NSOrderedAscending : NSOrderedDescending;
            }
            return [left compare:right];
        }];

        int hooked = 0;
        for (NSString *selectorName in names) {
            SEL selector = NSSelectorFromString(selectorName);
            Class owner = SLImplementingClass(target, selector);
            if (!owner) {
                continue;
            }
            if (SLSelectorHooked(owner, selector)) {
                continue;
            }
            Method method = class_getInstanceMethod(owner, selector);
            int argumentCount = SLObjectArgumentCount(method);
            if (argumentCount < 1) {
                SLLog(@"[hook] skipped %@ on %@ (%d)", selectorName, NSStringFromClass(owner),
                      argumentCount);
                continue;
            }
            IMP hookFunction = SLHookFunctionForArgumentCount(argumentCount);
            if (!hookFunction) {
                continue;
            }
            IMP original = NULL;
            hookMessageEx(owner, selector, hookFunction, &original);
            if (!original || SLIMPIsOneOfOurHooks(original)) {
                SLLog(@"[hook] refused %@ on %@ (original=%p)", selectorName,
                      NSStringFromClass(owner), original);
                if (original) {
                    class_replaceMethod(owner, selector, original, method_getTypeEncoding(method));
                }
                continue;
            }
            if (gHookCount >= 96) {
                SLLog(@"[hook] table full");
                break;
            }
            gHooks[gHookCount].cls = owner;
            gHooks[gHookCount].selector = selector;
            gHooks[gHookCount].original = original;
            gHookCount++;
            hooked++;
            SLLog(@"[hook] hooked %@ %@ argc=%d", NSStringFromClass(owner), selectorName,
                  argumentCount);
        }
        if (hooked > 0) {
            return;
        }
    }
    SLLog(@"[hook] no presentation method hooked");
}

#pragma mark - entry point

__attribute__((constructor, visibility("default"))) static void ShortLookRebornInit(void) {
    @autoreleasepool {
        SLResetLog();
        SLLog(@"=== ShortLook Reborn %s (%s) ===", APELIN_VERSION, APELIN_BUILD_ID);

        static os_log_t handle;
        handle = os_log_create(APELIN_PACKAGE_ID, "tweak");
        os_log_with_type(handle, OS_LOG_TYPE_DEFAULT, "ApelinLoaded %{public}s in %{public}s",
                         APELIN_BUILD_ID, "SpringBoard");

        SLInstallHooks();

        dispatch_async(dispatch_get_main_queue(), ^{
            [SLBannerPresenter shared];
            SLLog(@"[init] presenter ready, enabled=%d", [[SLBannerPresenter shared] isEnabled]);
        });
    }
}
