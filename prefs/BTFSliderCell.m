#import "BTFSliderCell.h"
#include <math.h>

@implementation BTFSliderCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (!self) return nil;
    UISlider *slider = [UISlider new];
    [slider addTarget:self action:@selector(axs_moved:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(axs_committed:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.contentView addSubview:slider];
    self.slider = slider;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.6;
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [button addTarget:self action:@selector(axs_edit) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:button];
    self.valueButton = button;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    [self axs_reloadState];
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self axs_reloadState];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    CGFloat width = CGRectGetWidth(bounds), height = CGRectGetHeight(bounds), pad = 15.0;
    self.textLabel.frame = CGRectMake(pad, 4.0, width - 90.0, 20.0);
    self.textLabel.font = [UIFont systemFontOfSize:13.0];
    self.textLabel.numberOfLines = 2;
    self.textLabel.adjustsFontSizeToFitWidth = YES;
    self.textLabel.minimumScaleFactor = 0.6;
    self.valueButton.frame = CGRectMake(width - 82.0, 0.0, 72.0, 24.0);
    self.slider.frame = CGRectMake(pad, height - 26.0, width - pad * 2.0, 24.0);
}

- (void)axs_reloadState {
    PSSpecifier *specifier = self.specifier;
    self.handler = (id<BTFSliderCellHandler>)specifier.target;
    self.textLabel.text = specifier.name;
    self.slider.minimumValue = [[specifier propertyForKey:@"axSliderMin"] floatValue];
    self.slider.maximumValue = [[specifier propertyForKey:@"axSliderMax"] floatValue];
    id<BTFSliderCellHandler> handler = self.handler;
    id value = [handler readPreferenceValue:specifier];
    if (value) self.slider.value = [value floatValue];
    [self axs_updateValue];
}

- (void)axs_updateValue {
    NSInteger decimals = [[self.specifier propertyForKey:@"decimals"] integerValue];
    NSString *text = [NSString stringWithFormat:@"%.*f", (int)decimals, self.slider.value];
    [self.valueButton setTitle:text forState:UIControlStateNormal];
    self.valueButton.accessibilityValue = text;
}

- (void)axs_moved:(UISlider *)sender { (void)sender; [self axs_updateValue]; }

- (void)axs_committed:(UISlider *)sender {
    NSInteger decimals = [[self.specifier propertyForKey:@"decimals"] integerValue];
    double factor = pow(10.0, (double)decimals);
    double rounded = round((double)sender.value * factor) / factor;
    [self.handler setPreferenceValue:@(rounded) specifier:self.specifier];
    [self axs_reloadState];
}

- (void)axs_edit { [self.handler axs_editSlider:self]; }

@end
