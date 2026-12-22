//
//  MainWindow.swift
//  LiveContainerSwiftUI
//
//  Adapted from zContainer's MainWindow for the multitasking window
//  management port: the main scene is recorded by the home screen router, which
//  mainline LiveContainer doesn't have, so this keeps only the fallback —
//  the foreground scene's window, or any scene's, which on iPhone is
//  always the only one.
//

import UIKit

@objc final class MainWindow: NSObject {
    /// The main window: the window of the scene in the foreground, or of
    /// any scene.
    @objc static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let fallback = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let found = fallback else {
            return nil
        }
        return found.keyWindow ?? found.windows.first
    }
}
