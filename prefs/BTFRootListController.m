#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import "BTFSliderCell.h"

@interface BTFRootListController : PSListController <BTFSliderCellHandler>
@property (nonatomic, copy) NSDictionary *pending;
@end

@implementation BTFRootListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"BigTime 字体";
    self.pending = @{};
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    CFPreferencesAppSynchronize(CFSTR("com.ning.bigtimefont"));
    self.pending = @{};
    [self setValue:nil forKey:@"_specifiers"];
    [self reloadSpecifiers];
}

- (NSArray *)specifiers {
    NSArray *cached = [self valueForKey:@"_specifiers"];
    if (cached) return cached;
    NSMutableArray *items = [NSMutableArray array];
    [items addObject:[PSSpecifier groupSpecifierWithName:@"系统字体"]];
    [items addObject:[self slider:@"字号比例" key:@"BigTimeFont.SizeScale" min:0.5 max:3.0 decimals:2]];

    NSArray *axes = [self readValue:@"BigTimeFont.DiscoveredAxes"];
    if ([axes isKindOfClass:[NSArray class]] && axes.count) {
        [items addObject:[PSSpecifier groupSpecifierWithName:@"当前系统字体支持的变化轴"]];
        for (NSDictionary *axis in axes) {
            NSNumber *identifier = axis[@"id"];
            if (![identifier isKindOfClass:[NSNumber class]]) continue;
            NSString *name = [axis[@"name"] isKindOfClass:[NSString class]] ? axis[@"name"] : identifier.stringValue;
            NSString *lower = name.lowercaseString;
            if ([lower containsString:@"weight"]) name = @"粗细";
            else if ([lower containsString:@"width"]) name = @"宽度";
            else if ([lower containsString:@"optical"]) name = @"光学字号";
            else if ([lower containsString:@"slant"]) name = @"倾斜";
            else if ([lower containsString:@"italic"]) name = @"斜体";
            else if ([lower containsString:@"grade"]) name = @"字重";
            else if ([lower containsString:@"soft"]) name = @"柔和度";
            NSString *key = [NSString stringWithFormat:@"BigTimeFont.Axis.%@", identifier];
            CGFloat minimum = [axis[@"min"] doubleValue];
            CGFloat maximum = [axis[@"max"] doubleValue];
            if (!(maximum > minimum)) continue;
            [items addObject:[self slider:name key:key min:minimum max:maximum decimals:2]];
        }
    } else {
        [items addObject:[PSSpecifier groupSpecifierWithName:@"当前系统字体没有可调变化轴；字号仍可调整。"]];
    }
    [self setValue:items forKey:@"_specifiers"];
    return items;
}

- (PSSpecifier *)slider:(NSString *)title key:(NSString *)key min:(CGFloat)minimum
                    max:(CGFloat)maximum decimals:(NSInteger)decimals {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:title
                                                              target:self
                                                                 set:@selector(setPreferenceValue:specifier:)
                                                                 get:@selector(readPreferenceValue:)
                                                              detail:nil
                                                                cell:PSSliderCell
                                                                edit:nil];
    [specifier setProperty:key forKey:@"key"];
    [specifier setProperty:@(minimum) forKey:@"axSliderMin"];
    [specifier setProperty:@(maximum) forKey:@"axSliderMax"];
    [specifier setProperty:@(decimals) forKey:@"decimals"];
    [specifier setProperty:[BTFSliderCell class] forKey:@"cellClass"];
    [specifier setProperty:@60 forKey:@"height"];
    [specifier setProperty:@"com.ning.bigtimefont" forKey:@"defaults"];
    return specifier;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    id value = self.pending[key] ?: [self readValue:key];
    if (value) return value;
    if ([key isEqualToString:@"BigTimeFont.SizeScale"]) return @1.0;
    for (NSDictionary *axis in [self readValue:@"BigTimeFont.DiscoveredAxes"]) {
        NSString *axisKey = [NSString stringWithFormat:@"BigTimeFont.Axis.%@", axis[@"id"]];
        if ([axisKey isEqualToString:key]) return axis[@"default"];
    }
    return nil;
}

- (id)readValue:(NSString *)key {
    if (!key) return nil;
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        CFSTR("com.ning.bigtimefont")));
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key || !value) return;
    NSMutableDictionary *pending = [self.pending mutableCopy] ?: [NSMutableDictionary dictionary];
    pending[key] = value;
    self.pending = pending;
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value,
                             CFSTR("com.ning.bigtimefont"));
    CFPreferencesAppSynchronize(CFSTR("com.ning.bigtimefont"));
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                          CFSTR("com.ning.bigtimefont/reload"), NULL, NULL, true);
}

- (void)axs_editSlider:(BTFSliderCell *)cell {
    PSSpecifier *specifier = cell.specifier;
    NSInteger decimals = [[specifier propertyForKey:@"decimals"] integerValue];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:specifier.name
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = [[specifier propertyForKey:@"axSliderMin"] doubleValue] < 0
            ? UIKeyboardTypeNumbersAndPunctuation : UIKeyboardTypeDecimalPad;
        field.text = [NSString stringWithFormat:@"%.*f", (int)decimals,
                      [[self readPreferenceValue:specifier] doubleValue]];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSString *raw = [alert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        raw = [raw stringByReplacingOccurrencesOfString:@"," withString:@"."];
        NSScanner *scanner = [NSScanner scannerWithString:raw ?: @""];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        double value = 0.0;
        if (![scanner scanDouble:&value] || !scanner.isAtEnd || !isfinite(value)) return;
        double minimum = [[specifier propertyForKey:@"axSliderMin"] doubleValue];
        double maximum = [[specifier propertyForKey:@"axSliderMax"] doubleValue];
        value = fmax(minimum, fmin(value, maximum));
        [self setPreferenceValue:@(value) specifier:specifier];
        [self reloadSpecifiers];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
