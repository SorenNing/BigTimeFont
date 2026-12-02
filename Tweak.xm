#include <Foundation/Foundation.h>
#include <UIKit/UIKit.h>
#include <CoreText/CoreText.h>
#include <math.h>
#include <substrate.h>
#include <objc/runtime.h>
#import <objc/message.h>

static NSString *const kAppID = @"com.ning.bigtimefont";
static NSString *const kScaleKey = @"BigTimeFont.SizeScale";
static NSString *const kAxesKey = @"BigTimeFont.DiscoveredAxes";
static NSString *const kReloadNotification = @"com.ning.bigtimefont/reload";
static const void *kBaseFontKey = &kBaseFontKey;
static const void *kAppliedFontKey = &kAppliedFontKey;
static const void *kBaseAttributedTextKey = &kBaseAttributedTextKey;
static const void *kAppliedAttributedTextKey = &kAppliedAttributedTextKey;
static const void *kLoggedClockLabelKey = &kLoggedClockLabelKey;
static const void *kLastHostScanKey = &kLastHostScanKey;
static NSHashTable<UIView *> *gClockLabels;
static IMP gOrigLabelSetFont;
static IMP gOrigAnimatingSetFont;
static IMP gOrigLabelSetAttributedText;
static IMP gOrigAnimatingSetAttributedText;
static IMP gOrigLabelSetText;
static IMP gOrigAnimatingSetText;
static __thread NSUInteger gFontMutationDepth;
static IMP gOrigAnimatingDidMoveToWindow;
static IMP gOrigProminentTimeDidMoveToWindow;
static IMP gOrigProminentTimeLayoutSubviews;
static IMP gOrigLockScreenDateDidMoveToWindow;
static IMP gOrigLockScreenDateLayoutSubviews;
static __thread BOOL gScanningTimeHost;

static void AxsHandleSetFont(id self, SEL cmd, UIFont *font, IMP original);
static void AxsReloadTrackedLabels(void);
static void AxsApplyLabelsInTimeHost(UIView *host);

static id AxsRead(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)kAppID));
}

static CGFloat AxsSizeScale(void) {
    id value = AxsRead(kScaleKey);
    double scale = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 1.0;
    if (!isfinite(scale)) return 1.0;
    return fmax(0.5, fmin(scale, 3.0));
}

static BOOL AxsIsClockLabel(UIView *view) {
    if (!view) return NO;
    Class animating = objc_getClass("_UIAnimatingLabel");
    BOOL isAnimatingLabel = animating && [view isKindOfClass:animating];
    BOOL isStandardLabel = [view isKindOfClass:[UILabel class]];
    if (!isAnimatingLabel && !isStandardLabel) return NO;

    BOOL isTimeLabelContext = NO;
    for (UIView *cursor = view; cursor; cursor = cursor.superview) {
        for (Class cls = object_getClass(cursor); cls; cls = class_getSuperclass(cls)) {
            NSString *name = NSStringFromClass(cls);
            if ([name isEqualToString:@"CSProminentTimeView"]) isTimeLabelContext = YES;
            if ([name isEqualToString:@"SBFLockScreenDateView"]) {
                Ivar timeIvar = class_getInstanceVariable(object_getClass(cursor), "_timeLabel");
                if (timeIvar) {
                    id timeLabel = object_getIvar(cursor, timeIvar);
                    if ([timeLabel isKindOfClass:[UIView class]] &&
                        (view == timeLabel || [view isDescendantOfView:(UIView *)timeLabel]))
                        isTimeLabelContext = YES;
                }
            }
        }
    }

    BOOL accepted = isTimeLabelContext && (isAnimatingLabel || isStandardLabel);
    if (accepted && !objc_getAssociatedObject(view, kLoggedClockLabelKey)) {
        objc_setAssociatedObject(view, kLoggedClockLabelKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"[BigTimeFont] clock-label-match class=%@ superclass=%@ window=%@ frame=%@",
              NSStringFromClass(object_getClass(view)),
              NSStringFromClass(class_getSuperclass(object_getClass(view))),
              view.window ? @"yes" : @"no", NSStringFromCGRect(view.frame));
    }
    return accepted;
}

static BOOL AxsIsSupportedClockLabel(UIView *view) {
    if (!view) return NO;
    Class label = objc_getClass("UILabel");
    Class animating = objc_getClass("_UIAnimatingLabel");
    return (label && [view isKindOfClass:label]) ||
           (animating && [view isKindOfClass:animating]);
}

static UIFont *AxsViewFont(UIView *view) {
    if (![view respondsToSelector:@selector(font)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(view, @selector(font));
}

static NSAttributedString *AxsViewAttributedText(UIView *view) {
    if (![view respondsToSelector:@selector(attributedText)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(view, @selector(attributedText));
}

static NSString *AxsAxisPreferenceKey(NSNumber *identifier) {
    return [NSString stringWithFormat:@"BigTimeFont.Axis.%@", identifier];
}

static void AxsPublishAxes(NSArray<NSDictionary *> *axes) {
    static NSString *lastSerialized = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:axes options:NSJSONWritingSortedKeys error:nil];
    NSString *serialized = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"[]";
    @synchronized ([NSObject class]) {
        if ([serialized isEqualToString:lastSerialized]) return;
        lastSerialized = [serialized copy];
        CFPreferencesSetAppValue((__bridge CFStringRef)kAxesKey,
                                 (__bridge CFPropertyListRef)axes,
                                 (__bridge CFStringRef)kAppID);
        CFPreferencesAppSynchronize((__bridge CFStringRef)kAppID);
    }
}

static void AxsReadFontAxes(CTFontRef font) {
    CFArrayRef copied = CTFontCopyVariationAxes(font);
    if (!copied) {
        AxsPublishAxes(@[]);
        return;
    }
    NSDictionary *current = CFBridgingRelease(CTFontCopyVariation(font));
    NSMutableArray *result = [NSMutableArray array];
    for (id item in (__bridge NSArray *)copied) {
        NSDictionary *axis = item;
        NSNumber *identifier = axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey];
        NSNumber *minimum = axis[(__bridge NSString *)kCTFontVariationAxisMinimumValueKey];
        NSNumber *maximum = axis[(__bridge NSString *)kCTFontVariationAxisMaximumValueKey];
        NSNumber *defaultValue = axis[(__bridge NSString *)kCTFontVariationAxisDefaultValueKey];
        id rawName = axis[(__bridge NSString *)kCTFontVariationAxisNameKey];
        if (!identifier || !minimum || !maximum) continue;
        NSString *name = [rawName isKindOfClass:[NSString class]] ? rawName : identifier.stringValue;
        [result addObject:@{@"id": identifier,
                            @"name": name,
                            @"min": minimum,
                            @"max": maximum,
                            @"default": current[identifier] ?: defaultValue ?: minimum}];
    }
    CFRelease(copied);
    AxsPublishAxes(result);
}

static UIFont *AxsAdjustedFont(UIFont *base) {
    if (!base) return nil;
    CGFloat size = MAX(1.0, base.pointSize * AxsSizeScale());
    CTFontRef source = CTFontCreateCopyWithAttributes((__bridge CTFontRef)base,
                                                      base.pointSize, NULL, NULL);
    if (!source) {
        UIFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorWithSize:size];
        return [UIFont fontWithDescriptor:descriptor size:size];
    }

    CFArrayRef axes = CTFontCopyVariationAxes(source);
    if (!axes || CFArrayGetCount(axes) == 0) {
        if (axes) CFRelease(axes);
        AxsPublishAxes(@[]);
        CFRelease(source);
        UIFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorWithSize:size];
        return [UIFont fontWithDescriptor:descriptor size:size];
    }

    AxsReadFontAxes(source);
    CFDictionaryRef current = CTFontCopyVariation(source);
    NSMutableDictionary *variations = current ? [(__bridge NSDictionary *)current mutableCopy]
                                               : [NSMutableDictionary dictionary];
    for (NSDictionary *axis in (__bridge NSArray *)axes) {
        NSNumber *identifier = axis[(__bridge NSString *)kCTFontVariationAxisIdentifierKey];
        NSNumber *minimum = axis[(__bridge NSString *)kCTFontVariationAxisMinimumValueKey];
        NSNumber *maximum = axis[(__bridge NSString *)kCTFontVariationAxisMaximumValueKey];
        if (!identifier || !minimum || !maximum) continue;
        id configured = AxsRead(AxsAxisPreferenceKey(identifier));
        if (![configured respondsToSelector:@selector(doubleValue)]) continue;
        double value = [configured doubleValue];
        if (!isfinite(value)) continue;
        value = fmax(minimum.doubleValue, fmin(value, maximum.doubleValue));
        variations[identifier] = @(value);
    }
    if (current) CFRelease(current);
    CFRelease(axes);

    if (variations.count == 0) {
        CFRelease(source);
        UIFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorWithSize:size];
        return [UIFont fontWithDescriptor:descriptor size:size];
    }

    NSMutableDictionary *ctAttributes = [NSMutableDictionary dictionary];
    ctAttributes[(__bridge NSString *)kCTFontVariationAttribute] = variations;
    CTFontDescriptorRef sourceDescriptor = CTFontCopyFontDescriptor(source);
    CTFontDescriptorRef variedDescriptor = CTFontDescriptorCreateCopyWithAttributes(
        sourceDescriptor, (__bridge CFDictionaryRef)ctAttributes);
    CTFontRef varied = CTFontCreateCopyWithAttributes(source, size, NULL, variedDescriptor);
    UIFont *result = nil;
    if (varied) result = CFBridgingRelease(varied);
    CFRelease(variedDescriptor);
    CFRelease(sourceDescriptor);
    CFRelease(source);
    if (result) return result;
    UIFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorWithSize:size];
    return [UIFont fontWithDescriptor:descriptor size:size];
}

static IMP AxsOriginalForLabel(UIView *label) {
    Class animating = objc_getClass("_UIAnimatingLabel");
    if (animating && [label isKindOfClass:animating] && gOrigAnimatingSetFont)
        return gOrigAnimatingSetFont;
    return gOrigLabelSetFont;
}

static void AxsApplyBaseFont(UIView *label, UIFont *base, IMP original) {
    if (!label || !base || !original || !AxsIsClockLabel(label)) return;
    objc_setAssociatedObject(label, kBaseFontKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIFont *adjusted = AxsAdjustedFont(base);
    if (!adjusted) return;
    objc_setAssociatedObject(label, kAppliedFontKey, adjusted, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ++gFontMutationDepth;
    @try {
        ((void (*)(id, SEL, id))original)(label, @selector(setFont:), adjusted);
    } @finally {
        --gFontMutationDepth;
    }
    if (!gClockLabels) gClockLabels = [NSHashTable weakObjectsHashTable];
    [gClockLabels addObject:label];
}

static void AxsHandleSetFont(id self, SEL cmd, UIFont *font, IMP original) {
    if (!original) return;
    if (gFontMutationDepth || !font || !AxsIsClockLabel((UIView *)self)) {
        ((void (*)(id, SEL, id))original)(self, cmd, font);
        return;
    }
    UIFont *applied = objc_getAssociatedObject(self, kAppliedFontKey);
    UIFont *base = (font == applied) ? objc_getAssociatedObject(self, kBaseFontKey) : font;
    AxsApplyBaseFont((UILabel *)self, base ?: font, original);
}

static void AxsLabelSetFont(id self, SEL cmd, UIFont *font) {
    AxsHandleSetFont(self, cmd, font, gOrigLabelSetFont);
}

static void AxsAnimatingLabelSetFont(id self, SEL cmd, UIFont *font) {
    AxsHandleSetFont(self, cmd, font, gOrigAnimatingSetFont ?: gOrigLabelSetFont);
}

static IMP AxsOriginalAttributedForLabel(UILabel *label) {
    Class animating = objc_getClass("_UIAnimatingLabel");
    if (animating && [label isKindOfClass:animating] && gOrigAnimatingSetAttributedText)
        return gOrigAnimatingSetAttributedText;
    return gOrigLabelSetAttributedText;
}

static void AxsApplyBaseAttributedText(UIView *label, NSAttributedString *base, IMP original) {
    if (!label || !base || !original || !AxsIsClockLabel(label)) return;
    objc_setAssociatedObject(label, kBaseAttributedTextKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableAttributedString *adjusted = [base mutableCopy];
    UIFont *fallbackFont = objc_getAssociatedObject(label, kBaseFontKey) ?: AxsViewFont(label);
    if (!objc_getAssociatedObject(label, kBaseFontKey) && fallbackFont)
        objc_setAssociatedObject(label, kBaseFontKey, fallbackFont, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSRange full = NSMakeRange(0, base.length);
    [base enumerateAttribute:NSFontAttributeName inRange:full options:0
                   usingBlock:^(id value, NSRange range, BOOL *stop) {
        (void)stop;
        UIFont *font = [value isKindOfClass:[UIFont class]] ? value : fallbackFont;
        UIFont *scaled = AxsAdjustedFont(font);
        if (scaled) [adjusted addAttribute:NSFontAttributeName value:scaled range:range];
    }];
    objc_setAssociatedObject(label, kAppliedAttributedTextKey, adjusted,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ++gFontMutationDepth;
    @try {
        ((void (*)(id, SEL, id))original)(label, @selector(setAttributedText:), adjusted);
    } @finally {
        --gFontMutationDepth;
    }
    if (!gClockLabels) gClockLabels = [NSHashTable weakObjectsHashTable];
    [gClockLabels addObject:label];
}

static void AxsClearAttributedState(UIView *label) {
    objc_setAssociatedObject(label, kBaseAttributedTextKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(label, kAppliedAttributedTextKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void AxsHandleSetAttributedText(id self, SEL cmd, NSAttributedString *text, IMP original) {
    UIView *view = (UIView *)self;
    if (!original) return;
    if (gFontMutationDepth || !text || !AxsIsClockLabel(view)) {
        if (!gFontMutationDepth && !text) AxsClearAttributedState(view);
        ((void (*)(id, SEL, id))original)(self, cmd, text);
        return;
    }
    NSAttributedString *applied = objc_getAssociatedObject(self, kAppliedAttributedTextKey);
    NSAttributedString *base = [text isEqualToAttributedString:applied]
        ? objc_getAssociatedObject(self, kBaseAttributedTextKey) : text;
    AxsApplyBaseAttributedText(view, base ?: text, original);
}

static void AxsLabelSetAttributedText(id self, SEL cmd, NSAttributedString *text) {
    AxsHandleSetAttributedText(self, cmd, text, gOrigLabelSetAttributedText);
}

static void AxsAnimatingLabelSetAttributedText(id self, SEL cmd, NSAttributedString *text) {
    AxsHandleSetAttributedText(self, cmd, text,
        gOrigAnimatingSetAttributedText ?: gOrigLabelSetAttributedText);
}

static void AxsHandleSetText(id self, SEL cmd, NSString *text, IMP original) {
    if (!original) return;
    if (!gFontMutationDepth && AxsIsClockLabel((UIView *)self))
        AxsClearAttributedState((UIView *)self);
    ((void (*)(id, SEL, id))original)(self, cmd, text);
}

static void AxsLabelSetText(id self, SEL cmd, NSString *text) {
    AxsHandleSetText(self, cmd, text, gOrigLabelSetText);
}

static void AxsAnimatingLabelSetText(id self, SEL cmd, NSString *text) {
    AxsHandleSetText(self, cmd, text, gOrigAnimatingSetText ?: gOrigLabelSetText);
}

static void AxsApplyCurrentFont(UIView *label) {
    if (gFontMutationDepth || !AxsIsClockLabel(label)) return;
    NSAttributedString *current = AxsViewAttributedText(label);
    NSAttributedString *baseText = objc_getAssociatedObject(label, kBaseAttributedTextKey);
    NSAttributedString *applied = objc_getAssociatedObject(label, kAppliedAttributedTextKey);
    IMP originalAttributed = AxsOriginalAttributedForLabel((UILabel *)label);
    if (current.length && originalAttributed) {
        if (!baseText || ![current isEqualToAttributedString:applied]) baseText = current;
        UIFont *font = AxsViewFont(label);
        if (!objc_getAssociatedObject(label, kBaseFontKey) && font)
            objc_setAssociatedObject(label, kBaseFontKey, font, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        AxsApplyBaseAttributedText(label, baseText, originalAttributed);
        return;
    }
    UIFont *base = objc_getAssociatedObject(label, kBaseFontKey);
    if (!base) base = AxsViewFont(label);
    AxsApplyBaseFont(label, base, AxsOriginalForLabel((UILabel *)label));
}

static void AxsVisitTimeHost(UIView *view) {
    if (!view) return;
    if (AxsIsSupportedClockLabel(view) && AxsIsClockLabel(view))
        AxsApplyCurrentFont(view);
    for (UIView *child in [view.subviews copy]) AxsVisitTimeHost(child);
}

static void AxsApplyLabelsInTimeHost(UIView *host) {
    if (!host || gScanningTimeHost) return;
    CFTimeInterval now = CACurrentMediaTime();
    NSNumber *last = objc_getAssociatedObject(host, kLastHostScanKey);
    if (last && now - last.doubleValue < 0.10) return;
    objc_setAssociatedObject(host, kLastHostScanKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    gScanningTimeHost = YES;
    AxsVisitTimeHost(host);
    gScanningTimeHost = NO;
}

static void AxsProminentTimeDidMoveToWindow(id self, SEL cmd) {
    if (gOrigProminentTimeDidMoveToWindow)
        ((void (*)(id, SEL))gOrigProminentTimeDidMoveToWindow)(self, cmd);
    AxsApplyLabelsInTimeHost((UIView *)self);
}

static void AxsProminentTimeLayoutSubviews(id self, SEL cmd) {
    if (gOrigProminentTimeLayoutSubviews)
        ((void (*)(id, SEL))gOrigProminentTimeLayoutSubviews)(self, cmd);
    AxsApplyLabelsInTimeHost((UIView *)self);
}

static void AxsLockScreenDateDidMoveToWindow(id self, SEL cmd) {
    if (gOrigLockScreenDateDidMoveToWindow)
        ((void (*)(id, SEL))gOrigLockScreenDateDidMoveToWindow)(self, cmd);
    AxsApplyLabelsInTimeHost((UIView *)self);
}

static void AxsLockScreenDateLayoutSubviews(id self, SEL cmd) {
    if (gOrigLockScreenDateLayoutSubviews)
        ((void (*)(id, SEL))gOrigLockScreenDateLayoutSubviews)(self, cmd);
    AxsApplyLabelsInTimeHost((UIView *)self);
}

static void AxsAnimatingDidMoveToWindow(id self, SEL cmd) {
    if (gOrigAnimatingDidMoveToWindow)
        ((void (*)(id, SEL))gOrigAnimatingDidMoveToWindow)(self, cmd);
    UIView *view = (UIView *)self;
    if (AxsIsSupportedClockLabel(view)) AxsApplyCurrentFont(view);
}

static BOOL gHostHookInstallDone;

static void AxsInstallHostHook(const char *className, SEL selector,
                               IMP replacement, IMP *original) {
    Class cls = objc_getClass(className);
    if (!cls || !class_getInstanceMethod(cls, selector)) {
        NSLog(@"[BigTimeFont] host-hook-unavailable class=%s selector=%@",
              className, NSStringFromSelector(selector));
        return;
    }
    MSHookMessageEx(cls, selector, replacement, original);
}

static void AxsInstallTimeHostHooks(void) {
    if (gHostHookInstallDone) return;
    gHostHookInstallDone = YES;
    AxsInstallHostHook("CSProminentTimeView", @selector(didMoveToWindow),
                       (IMP)AxsProminentTimeDidMoveToWindow,
                       &gOrigProminentTimeDidMoveToWindow);
    AxsInstallHostHook("CSProminentTimeView", @selector(layoutSubviews),
                       (IMP)AxsProminentTimeLayoutSubviews,
                       &gOrigProminentTimeLayoutSubviews);
    AxsInstallHostHook("SBFLockScreenDateView", @selector(didMoveToWindow),
                       (IMP)AxsLockScreenDateDidMoveToWindow,
                       &gOrigLockScreenDateDidMoveToWindow);
    AxsInstallHostHook("SBFLockScreenDateView", @selector(layoutSubviews),
                       (IMP)AxsLockScreenDateLayoutSubviews,
                       &gOrigLockScreenDateLayoutSubviews);
}

static void AxsReloadTrackedLabels(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        CFPreferencesAppSynchronize((__bridge CFStringRef)kAppID);
        for (UIView *label in gClockLabels.allObjects) AxsApplyCurrentFont(label);
    });
}

static void AxsReloadCallback(CFNotificationCenterRef center, void *observer,
                              CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    AxsReloadTrackedLabels();
}

__attribute__((constructor)) static void AxsFontTweakInit(void) {
    NSString *bundle = [NSBundle mainBundle].bundleIdentifier;
    if (![bundle isEqualToString:@"com.apple.springboard"]) return;

    Class label = objc_getClass("UILabel");
    if (label && class_getInstanceMethod(label, @selector(setFont:)))
        MSHookMessageEx(label, @selector(setFont:), (IMP)AxsLabelSetFont, &gOrigLabelSetFont);
    Class animating = objc_getClass("_UIAnimatingLabel");
    if (animating && class_getInstanceMethod(animating, @selector(setFont:)))
        MSHookMessageEx(animating, @selector(setFont:), (IMP)AxsAnimatingLabelSetFont,
                        &gOrigAnimatingSetFont);
    if (label && class_getInstanceMethod(label, @selector(setAttributedText:)))
        MSHookMessageEx(label, @selector(setAttributedText:), (IMP)AxsLabelSetAttributedText,
                        &gOrigLabelSetAttributedText);
    if (animating && class_getInstanceMethod(animating, @selector(setAttributedText:)))
        MSHookMessageEx(animating, @selector(setAttributedText:),
                        (IMP)AxsAnimatingLabelSetAttributedText,
                        &gOrigAnimatingSetAttributedText);

    if (label && class_getInstanceMethod(label, @selector(setText:)))
        MSHookMessageEx(label, @selector(setText:), (IMP)AxsLabelSetText, &gOrigLabelSetText);
    if (animating && class_getInstanceMethod(animating, @selector(setText:)))
        MSHookMessageEx(animating, @selector(setText:), (IMP)AxsAnimatingLabelSetText,
                        &gOrigAnimatingSetText);

    AxsInstallTimeHostHooks();
    if (animating && class_getInstanceMethod(animating, @selector(didMoveToWindow)))
        MSHookMessageEx(animating, @selector(didMoveToWindow),
                        (IMP)AxsAnimatingDidMoveToWindow,
                        &gOrigAnimatingDidMoveToWindow);

    NSLog(@"[BigTimeFont] loaded; UILabel=%@ _UIAnimatingLabel=%@ CSProminentTimeView=%@",
          label ? @"yes" : @"no", animating ? @"yes" : @"no",
          objc_getClass("CSProminentTimeView") ? @"yes" : @"no");

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                    AxsReloadCallback,
                                    (__bridge CFStringRef)kReloadNotification,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}
