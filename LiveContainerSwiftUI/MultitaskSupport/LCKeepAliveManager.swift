//
//  LCKeepAliveManager.swift
//  LiveContainer
//
//  Light keep-alive: silent audio loop so the host (and its guest
//  extension processes) are not suspended immediately on backgrounding.
//  Off by default; only runs while at least one multitask guest exists.
//

import AVFoundation
import Foundation
import UIKit

@objc class LCKeepAliveManager: NSObject {
    @objc static let shared = LCKeepAliveManager()

    static let defaultsKey = "LCKeepAliveAudio"

    private var player: AVAudioPlayer?
    private var guestCount = 0
    private var observingInterruption = false
    // Guest scene re-assert blocks, keyed by container dataUUID.
    // A guest may pause itself when the host backgrounds (scene
    // deactivation); re-asserting foreground keeps it running.
    private var sceneReassertBlocks: [String: () -> Void] = [:]
    private var observingLifecycle = false
    // Silent loop runs only while host is in background; foreground stops it.
    private var isHostInBackground = false

    private var isEnabled: Bool {
        LCUtils.appGroupUserDefault.bool(forKey: Self.defaultsKey)
    }

    /// Called when a multitask guest registers / unregisters.
    @objc func guestCountChanged(_ count: Int) {
        guestCount = count
        observeLifecycleIfNeeded()
        refresh()
    }

    @objc func registerSceneReassert(forContainer container: String, block: @escaping () -> Void) {
        sceneReassertBlocks[container] = block
        observeLifecycleIfNeeded()
    }

    @objc func unregisterSceneReassert(forContainer container: String) {
        sceneReassertBlocks.removeValue(forKey: container)
    }

    private func observeLifecycleIfNeeded() {
        guard !observingLifecycle else { return }
        observingLifecycle = true
        isHostInBackground = UIApplication.shared.applicationState == .background
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hostDidEnterBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(hostWillEnterForeground),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @objc private func hostDidEnterBackground() {
        isHostInBackground = true
        guard isEnabled, guestCount > 0 else { return }
        // Audio loop must be running before suspension; (re)start, then
        // re-assert every guest scene foreground so guests don't pause.
        start()
        reassertGuestScenes()
    }

    @objc private func hostWillEnterForeground() {
        isHostInBackground = false
        stop()
        guard isEnabled, guestCount > 0 else { return }
        reassertGuestScenes()
    }

    private func reassertGuestScenes() {
        for block in sceneReassertBlocks.values { block() }
        NSLog("[LCKeepAlive] re-asserted %d guest scene(s)", sceneReassertBlocks.count)
    }

    /// Called when the settings toggle changes.
    @objc func refresh() {
        observeLifecycleIfNeeded()
        if isEnabled && guestCount > 0 && isHostInBackground {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        if player?.isPlaying == true { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            // Large IO buffer: fewer CPU wakeups while looping silence.
            try? session.setPreferredIOBufferDuration(0.5)
            try session.setActive(true)
        } catch {
            NSLog("[LCKeepAlive] audio session failed: %@", error.localizedDescription)
            return
        }
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silentWAVData())
            player?.numberOfLoops = -1
            player?.volume = 0
            player?.prepareToPlay()
        }
        observeInterruptionIfNeeded()
        player?.play()
        NSLog("[LCKeepAlive] started (guests=%d)", guestCount)
    }

    private func stop() {
        guard player != nil else { return }
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        NSLog("[LCKeepAlive] stopped")
    }

    private func observeInterruptionIfNeeded() {
        guard !observingInterruption else { return }
        observingInterruption = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        if type == .ended {
            // Resume regardless of shouldResume: silence must keep looping
            // for keep-alive; it mixes with other audio and makes no sound.
            if isEnabled && guestCount > 0 && isHostInBackground {
                try? AVAudioSession.sharedInstance().setActive(true)
                player?.play()
                NSLog("[LCKeepAlive] resumed after interruption")
            }
        }
    }

    /// 10 seconds of 8 kHz 16-bit mono silence as WAV data.
    private static func silentWAVData() -> Data {
        let sampleRate = 8000
        let seconds = 10
        let dataBytes = sampleRate * seconds * 2
        var data = Data()
        func appendString(_ s: String) { data.append(s.data(using: .ascii)!) }
        func appendUInt32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func appendUInt16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        appendString("RIFF")
        appendUInt32(UInt32(36 + dataBytes))
        appendString("WAVE")
        appendString("fmt ")
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2)) // byte rate
        appendUInt16(2) // block align
        appendUInt16(16) // bits per sample
        appendString("data")
        appendUInt32(UInt32(dataBytes))
        data.append(Data(count: dataBytes))
        return data
    }
}
