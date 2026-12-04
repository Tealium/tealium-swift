//
//  TealiumDelegateProxyLoader.m
//  TealiumCore
//
//  Created by Enrico Zannini on 18/10/21.
//  Copyright © 2021 Tealium, Inc. All rights reserved.
//

#import "TealiumDelegateProxyLoader.h"
#if TARGET_OS_IOS

#ifdef SWIFT_PACKAGE
@import TealiumCore;
#else
#import <TealiumCore/TealiumCore-Swift.h>
#endif

@implementation TealiumDelegateProxyLoader

+(void)load {
    [TealiumDelegateProxy setup];
}

@end
#endif
