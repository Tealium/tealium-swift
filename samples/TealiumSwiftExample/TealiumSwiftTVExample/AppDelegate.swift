//
//  AppDelegate.swift
//  TealiumSwiftTVExample
//
//  Copyright © 2019 Tealium. All rights reserved.
//

import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        _ = TealiumHelper.shared
        return true
    }

}
