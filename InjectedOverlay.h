#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface InjectedOverlay : NSObject

+ (instancetype)shared;

- (void)show;    // 显示悬浮球
- (void)hide;    // 完全隐藏

@end

NS_ASSUME_NONNULL_END