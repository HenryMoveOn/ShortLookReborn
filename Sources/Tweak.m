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

// One notification travels through several lists before it is shown, and its
// identifier is not always the same object by then. The key is what the user sees
// on the card, so the same notification can only reach the card once.
static BOOL SLRecentlyPresented(NSString *key) {
    if (key.length == 0) {
        return NO;
    }
    static NSMutableDictionary<NSString *, NSNumber *> *recent;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ recent = [NSMutableDictionary dictionary]; });

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    for (NSString *existing in [recent allKeys]) {
        if (now - recent[existing].doubleValue > 6.0) {
            [recent removeObjectForKey:existing];
        }
    }
    NSNumber *last = recent[key];
    if (last && (now - last.doubleValue) < 4.0) {
        return YES;
    }
    recent[key] = @(now);
    return NO;
}

static void SLPresentForRequest(id request, SEL selector, Class senderClass) {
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

    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", bundleID ?: @"", title ?: @"", body ?: @""];
    if (SLRecentlyPresented(key)) {
        SLLog(@"[hook] duplicate ignored (%@) %@ / %@", NSStringFromSelector(selector), bundleID, title);
        return;
    }

    SLLog(@"[hook] presenting via %@ %@ / %@", NSStringFromClass(senderClass),
          bundleID, title);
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
                SLPresentForRequest(request, selector, object_getClass(self));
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

// The selectors that carry a notification request to something that shows it. The scan
// below runs them against every class's own method list, because the pass that puts a
// notification on the lock screen is not the banner destination used when unlocked.
static BOOL SLSelectorLooksPresentational(NSString *selectorName) {
    static NSSet<NSString *> *wanted;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        wanted = [NSSet setWithArray:@[@"postNotificationRequest:",
                                       @"postNotificationRequests:",
                                       @"presentNotificationRequest:",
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

#if SL_DEBUG_TRIGGER
/// Debug builds only: which SpringBoard classes could show the system banner, and the
/// methods that would show it. Printed once at launch so the system banner can be found
/// and suppressed by name instead of by guesswork.
static void SLDumpBannerClasses(void) {
    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);
    if (!classes) {
        return;
    }
    int lines = 0;
    for (unsigned int index = 0; index < classCount && lines < 400; index++) {
        Class cls = classes[index];
        if (!cls || class_isMetaClass(cls)) {
            continue;
        }
        NSString *name = NSStringFromClass(cls);
        BOOL candidate = [name containsString:@"Banner"] ||
                         [name containsString:@"NotificationPresenter"] ||
                         [name containsString:@"AlertQueue"];
        if (!candidate) {
            continue;
        }
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0; methods && methodIndex < methodCount && lines < 400; methodIndex++) {
            NSString *selectorName = NSStringFromSelector(method_getName(methods[methodIndex]));
            BOOL interesting = [selectorName containsString:@"present"] ||
                               [selectorName containsString:@"post"] ||
                               [selectorName containsString:@"show"] ||
                               [selectorName containsString:@"insert"];
            if (!interesting) {
                continue;
            }
            SLLog(@"[dump] %@ %@", name, selectorName);
            lines++;
        }
        if (methods) {
            free(methods);
        }
    }
    free(classes);
}
#endif

// The class that implements the selector is the one to hook: a subclass that merely
// inherits it hands back the superclass's (already hooked) IMP as "original".
static BOOL SLSelectorHooked(Class cls, SEL selector) {
    for (int index = 0; index < gHookCount; index++) {
        if (gHooks[index].cls == cls && gHooks[index].selector == selector) {
            return YES;
        }
    }
    return NO;
}

static void SLInstallHooks(void) {
    SLHookMessageExFunction hookMessageEx = SLHookMessageExPointer();
    if (!hookMessageEx) {
        SLLog(@"[hook] MSHookMessageEx unavailable");
        return;
    }
#if SL_DEBUG_TRIGGER
    // Only when asked for with a file: the list is long, and a launch that does not
    // need it should leave the log readable.
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/private/var/tmp/shortlookReborn.dump"]) {
        SLDumpBannerClasses();
    }
#endif

    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);
    if (!classes) {
        SLLog(@"[hook] no class list");
        return;
    }

    int hooked = 0;
    for (unsigned int index = 0; index < classCount; index++) {
        Class cls = classes[index];
        if (!cls || class_isMetaClass(cls)) {
            continue;
        }
        // Only the class's own method list: a method it merely inherits belongs to
        // another class, and replacing it here would hand back that class's hooked IMP
        // as "original" — the trampoline calling itself.
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0; methods && methodIndex < methodCount; methodIndex++) {
            NSString *selectorName = NSStringFromSelector(method_getName(methods[methodIndex]));
            if (!SLSelectorLooksPresentational(selectorName)) {
                continue;
            }
            SEL selector = method_getName(methods[methodIndex]);
            if (SLSelectorHooked(cls, selector)) {
                continue;
            }
            int argumentCount = SLObjectArgumentCount(methods[methodIndex]);
            if (argumentCount < 1) {
                continue;
            }
            IMP hookFunction = SLHookFunctionForArgumentCount(argumentCount);
            if (!hookFunction) {
                continue;
            }
            IMP original = NULL;
            hookMessageEx(cls, selector, hookFunction, &original);
            if (!original || SLIMPIsOneOfOurHooks(original)) {
                SLLog(@"[hook] refused %@ %@ (original=%p)", NSStringFromClass(cls), selectorName,
                      original);
                if (original) {
                    class_replaceMethod(cls, selector, original,
                                        method_getTypeEncoding(methods[methodIndex]));
                }
                continue;
            }
            if (gHookCount >= 96) {
                SLLog(@"[hook] table full");
                break;
            }
            gHooks[gHookCount].cls = cls;
            gHooks[gHookCount].selector = selector;
            gHooks[gHookCount].original = original;
            gHookCount++;
            hooked++;
            SLLog(@"[hook] hooked %@ %@ argc=%d", NSStringFromClass(cls), selectorName,
                  argumentCount);
        }
        if (methods) {
            free(methods);
        }
        if (gHookCount >= 96) {
            break;
        }
    }
    free(classes);
    SLLog(@"[hook] %d delivery methods hooked", hooked);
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
