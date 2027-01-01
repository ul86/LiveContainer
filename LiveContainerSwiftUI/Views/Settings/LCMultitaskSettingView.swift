//
//  LCMultitaskSettingView.swift
//  LiveContainer
//
//  Created by s s on 2026/3/21.
//

import SwiftUI

@available(iOS 16.0, *)
struct LCMultitaskSettingView: View {
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("LCLaunchInMultitaskMode") var launchInMultitaskMode = false
    @AppStorage("LCLaunchMultitaskMaximized") var launchMultitaskMaximized = false
    @AppStorage("LCMultitaskBottomWindowBar", store: LCUtils.appGroupUserDefault) var bottomWindowBar = false
    @AppStorage("LCAutoEndPiP", store: LCUtils.appGroupUserDefault) var autoEndPiP = false
    @AppStorage("LCSkipTerminatedScreen", store: LCUtils.appGroupUserDefault) var skipTerminatedScreen = false
    @AppStorage("LCRestartTerminatedApp", store: LCUtils.appGroupUserDefault) var restartTerminatedApp = false
    @AppStorage("LCMaxOneAppOnStage", store: LCUtils.appGroupUserDefault) var onlyOneAppOnStage = false
    @AppStorage("LCDockWidth", store: LCUtils.appGroupUserDefault) var dockWidth: Double = 80
    @AppStorage("LCHideCollapsedDock", store: LCUtils.appGroupUserDefault) var hideCollapsedDock: Bool = false
    @AppStorage("LCRedirectURLToHost", store: LCUtils.appGroupUserDefault) var redirectURLToHost = false
    @AppStorage("LCKeepAliveAudio", store: LCUtils.appGroupUserDefault) var keepAliveAudio = false
    // Standard defaults on purpose: the guest reads lcUserDefaults,
    // which is the host process's standard defaults.
    @AppStorage("LCShowHomeButtonInApps") var showHomeButtonInApps = false
    @State private var guestSelfTestSummary: String?
    @State private var guestSelfTestScreenshot: UIImage?
    @State private var guestSelfTestRunning = false
    
    var body: some View {
        List {
            Section {
                if(UIApplication.shared.supportsMultipleScenes) {
                    Picker(selection: $multitaskMode) {
                        Text("lc.settings.multitaskMode.virtualWindow".loc).tag(MultitaskMode.virtualWindow)
                        Text("lc.settings.multitaskMode.nativeWindow".loc).tag(MultitaskMode.nativeWindow)
                    } label: {
                        Text("lc.settings.multitaskMode".loc)
                    }
                }
                Toggle(isOn: $launchInMultitaskMode) {
                    Text("lc.settings.autoLaunchInMultitaskMode".loc)
                }
                Toggle(isOn: $showHomeButtonInApps) {
                    Text("zc.settings.homeButtonInApps".loc)
                }
                
                if multitaskMode == .virtualWindow {
                    Toggle(isOn: $launchMultitaskMaximized) {
                        Text("lc.settings.launchMultitaskMaximized".loc)
                    }
                    if launchMultitaskMaximized {
                        Toggle(isOn: $onlyOneAppOnStage) {
                            Text("lc.settings.onlyOneAppOnStage".loc)
                        }
                    }
                    Toggle(isOn: $autoEndPiP) {
                        Text("lc.settings.autoEndPiP".loc)
                    }
                    Toggle(isOn: $skipTerminatedScreen) {
                        Text("lc.settings.skipTerminatedScreen".loc)
                    }
                    if skipTerminatedScreen {
                        Toggle(isOn: $restartTerminatedApp) {
                            Text("lc.settings.restartTerminatedApp".loc)
                        }
                    }
                    Toggle(isOn: $bottomWindowBar) {
                        Text("lc.settings.bottomWindowBar".loc)
                    }
                    Toggle(isOn: $redirectURLToHost) {
                        Text("lc.settings.redirectURLToHost".loc)
                    }
                    Toggle(isOn: $keepAliveAudio) {
                        Text("lc.settings.keepAliveAudio".loc)
                    }
                    .onChange(of: keepAliveAudio) { _ in
                        LCKeepAliveManager.shared.refresh()
                    }

                }
            }
            
            Section {
                Button {
                    guestSelfTestRunning = true
                    guestSelfTestSummary = "已发给前台客体，等它自己点中心并截图回传…"
                    LCGuestCommandTester.shared.runSelfTest { summary, screenshot in
                        guestSelfTestRunning = false
                        guestSelfTestSummary = summary
                        guestSelfTestScreenshot = screenshot
                    }
                } label: {
                    Text("接口验证：客体自点+截图")
                }
                .disabled(guestSelfTestRunning)
                if let guestSelfTestSummary {
                    Text(guestSelfTestSummary)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if let guestSelfTestScreenshot {
                    Image(uiImage: guestSelfTestScreenshot)
                        .resizable()
                        .scaledToFit()
                        .cornerRadius(12)
                }
            } header: {
                Text("复合浮窗接口（第1步）")
            } footer: {
                Text("先在多任务里打开一个应用再点。分屏长按分隔条进复合浮窗，浮窗里两个应用都能直接点。")
            }

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("lc.settings.dockWidth".loc)
                            .foregroundColor(.primary)
                        Spacer()
                        Text("\(Int(dockWidth))px")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                    Slider(value: $dockWidth, in: 20...120) {
                        Text("lc.settings.dockWidth".loc)
                    }
                    .tint(.accentColor)
                }
                .padding(.vertical, 4)
                Toggle(isOn: $hideCollapsedDock) {
                    Text("lc.settings.hideCollapsedDock".loc)
                }
            }
        }
        .navigationTitle("lc.appBanner.multitask".loc)
        .navigationBarTitleDisplayMode(.inline)
    }
}
