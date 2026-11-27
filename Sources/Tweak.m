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
    SEL selector;
    IMP original;
} SLHookEntry;

static SLHookEntry gHooks[8];
static int gHookCount;

static IMP SLOriginalIMP(SEL selector) {
    for (int index = 0; index < gHookCount; index++) {
        if (gHooks[index].selector == selector) {
            return gHooks[index].original;
        }
    }
    return NULL;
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
    if (callCount < 40) {
        callCount++;
        SLLog(@"[hook] call %@ argc=%d", NSStringFromSelector(selector), count);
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
    IMP original = SLOriginalIMP(selector);
    id __unsafe_unretained arguments[1] = {arg1};
    if (original) {
        ((void (*)(id, SEL, id))original)(self, selector, arg1);
    }
    SLHandleHookCall(self, selector, 1, arguments);
}

static void SLHook2(id self, SEL selector, id arg1, id arg2) {
    IMP original = SLOriginalIMP(selector);
    id __unsafe_unretained arguments[2] = {arg1, arg2};
    if (original) {
        ((void (*)(id, SEL, id, id))original)(self, selector, arg1, arg2);
    }
    SLHandleHookCall(self, selector, 2, arguments);
}

static void SLHook3(id self, SEL selector, id arg1, id arg2, id arg3) {
    IMP original = SLOriginalIMP(selector);
    id __unsafe_unretained arguments[3] = {arg1, arg2, arg3};
    if (original) {
        ((void (*)(id, SEL, id, id, id))original)(self, selector, arg1, arg2, arg3);
    }
    SLHandleHookCall(self, selector, 3, arguments);
}

static void SLHook4(id self, SEL selector, id arg1, id arg2, id arg3, id arg4) {
    IMP original = SLOriginalIMP(selector);
    id __unsafe_unretained arguments[4] = {arg1, arg2, arg3, arg4};
    if (original) {
        ((void (*)(id, SEL, id, id, id, id))original)(self, selector, arg1, arg2, arg3, arg4);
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

static BOOL SLSelectorLooksPresentational(NSString *selectorName) {
    if (![selectorName containsString:@"otification"]) {
        return NO;
    }
    if (!([selectorName hasPrefix:@"post"] || [selectorName hasPrefix:@"present"] ||
          [selectorName hasPrefix:@"coalesce"] || [selectorName hasPrefix:@"add"])) {
        return NO;
    }
    NSArray<NSString *> *rejected = @[@"canReceive", @"withdraw", @"remove", @"modify", @"destination",
                                      @"destinations", @"suppress", @"observe", @"register", @"will",
                                      @"did", @"_"];
    for (NSString *fragment in rejected) {
        if ([selectorName containsString:fragment]) {
            return NO;
        }
    }
    return YES;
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

    for (NSArray *candidate in candidates) {
        Class target = NSClassFromString(candidate[1]);
        if (!target) {
            continue;
        }

        NSMutableArray<NSArray *> *matches = [NSMutableArray array];
        Class cursor = target;
        for (int depth = 0; cursor && depth < 4; depth++) {
            unsigned int methodCount = 0;
            Method *methods = class_copyMethodList(cursor, &methodCount);
            for (unsigned int index = 0; methods && index < methodCount; index++) {
                NSString *selectorName = NSStringFromSelector(method_getName(methods[index]));
                if (!SLSelectorLooksPresentational(selectorName)) {
                    continue;
                }
                int argumentCount = SLObjectArgumentCount(methods[index]);
                if (argumentCount < 1) {
                    SLLog(@"[hook] skipped %@ (%d)", selectorName, argumentCount);
                    continue;
                }
                [matches addObject:@[@(argumentCount), selectorName]];
            }
            if (methods) {
                free(methods);
            }
            cursor = class_getSuperclass(cursor);
        }
        if (matches.count == 0) {
            continue;
        }
        [matches sortUsingComparator:^NSComparisonResult(NSArray *left, NSArray *right) {
            NSString *leftName = left[1];
            NSString *rightName = right[1];
            BOOL leftExact = [leftName isEqualToString:@"postNotificationRequest:"];
            BOOL rightExact = [rightName isEqualToString:@"postNotificationRequest:"];
            if (leftExact != rightExact) {
                return leftExact ? NSOrderedAscending : NSOrderedDescending;
            }
            return [leftName compare:rightName];
        }];

        int hooked = 0;
        for (NSArray *match in matches) {
            if (hooked >= 3) {
                break;
            }
            int argumentCount = [match[0] intValue];
            NSString *selectorName = match[1];
            IMP hookFunction = SLHookFunctionForArgumentCount(argumentCount);
            if (!hookFunction) {
                continue;
            }
            SEL selector = NSSelectorFromString(selectorName);
            SLHookMessageExFunction hookMessageEx = SLHookMessageExPointer();
            if (!hookMessageEx) {
                SLLog(@"[hook] MSHookMessageEx unavailable");
                return;
            }
            IMP original = NULL;
            hookMessageEx(target, selector, hookFunction, &original);
            if (!original) {
                SLLog(@"[hook] failed to hook %@", selectorName);
                continue;
            }
            if (gHookCount < 8) {
                gHooks[gHookCount].selector = selector;
                gHooks[gHookCount].original = original;
                gHookCount++;
            }
            hooked++;
            SLLog(@"[hook] hooked %@ %@ argc=%d", candidate[1], selectorName, argumentCount);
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
