//
//  UIViewController+TealiumTracker.m
//
//  Copyright (c) 2013 Tealium. All rights reserved.
//

#import "UIViewController+TealiumTracker.h"

#if TARGET_OS_IOS || TARGET_OS_TV
#ifdef SWIFT_PACKAGE
@import TealiumAutotracking;
#else
#import <TealiumAutotracking/TealiumAutotracking-Swift.h>
#endif

@implementation UIViewController (TealiumTracker)

+ (void)load {
    [self setUp];
}

@end
#endif
