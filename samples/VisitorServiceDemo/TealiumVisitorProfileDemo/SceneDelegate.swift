//
//  SceneDelegate.swift
//  TealiumVisitorProfileDemo
//
//  Copyright © 2026 Tealium. All rights reserved.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Always adopt a light interface style.
        window?.overrideUserInterfaceStyle = .light
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        TealiumHelper.killTrace(traceId: tealiumTraceId)
    }

}
