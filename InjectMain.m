#import <UIKit/UIKit.h>
#import "InjectedOverlay.h"

static void showOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[InjectedOverlay shared] show];
    });
}

__attribute__((constructor))
static void injected_main(void) {
    NSLog(@"[Overlay] dylib loaded");

    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
        __block id observer =
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(NSNotification *note) {
                [[NSNotificationCenter defaultCenter] removeObserver:observer];
                showOverlay();
            }];
    } else {
        showOverlay();
    }
}