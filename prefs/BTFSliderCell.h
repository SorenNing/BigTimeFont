#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSTableCell.h>
#import <Preferences/PSSpecifier.h>

@protocol BTFSliderCellHandler <NSObject>
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)axs_editSlider:(id)cell;
@end

@interface BTFSliderCell : PSTableCell {
    __weak id<BTFSliderCellHandler> _handler;
    UISlider *_slider;
    UIButton *_valueButton;
}
@property (strong, nonatomic) UISlider *slider;
@property (strong, nonatomic) UIButton *valueButton;
@property (weak, nonatomic) id<BTFSliderCellHandler> handler;
- (void)axs_reloadState;
- (void)axs_edit;
@end
