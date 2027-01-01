//
//  LCMultitaskPicker.swift
//  LiveContainerSwiftUI
//
//  Transplant wiring (zContainer outer multitasking UI, adapted): the app
//  picker the multitask dock's plus and the iPhone split screen offer.
//  zContainer draws these from its Home Screen layer (HomeAppPickerGrid /
//  HomeAddAppSheet / HomeSplitScreenPicker); mainline has no Home Screen,
//  so the same surfaces live here in one file, using mainline's app icon
//  (iconIsDarkIcon) instead of zContainer's Home icon cache. Candidate
//  rules, titles, geometry and cancellation follow zContainer; see
//  PORTING.md. Keep this file self-contained so an upstream update only
//  replays the LCAppListView wiring.
//

import SwiftUI

/// Apps to pick from, icons and names in a grid, as many to a row as fit
/// (four on iPhone), after zContainer's HomeAppPickerGrid.
@available(iOS 16.0, *)
struct LCMultitaskAppPickerGrid: View {
    let apps: [LCAppModel]
    let onPick: (LCAppModel) -> Void

    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 0)], spacing: 18) {
            ForEach(apps, id: \.self) { app in
                Button {
                    onPick(app)
                } label: {
                    VStack(spacing: 6) {
                        IconImageView(icon: app.appInfo.iconIsDarkIcon(darkModeIcon) ?? UIImage())
                            .frame(width: 60, height: 60)
                        Text(app.appInfo.displayName() ?? "")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .frame(width: 72)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(app.appInfo.displayName() ?? "")
            }
        }
    }
}

/// The apps the multitask dock's plus offers, in a dark sheet over
/// everything, after zContainer's HomeAddAppSheet.
@available(iOS 16.0, *)
struct LCMultitaskAddAppSheet: View {
    let apps: [LCAppModel]
    let onPick: (LCAppModel) -> Void
    let onClose: () -> Void

    var body: some View {
        NavigationView {
            Group {
                if apps.isEmpty {
                    VStack(spacing: 8) {
                        Label("zc.multitask.addApp".loc, systemImage: "square.stack")
                            .font(.headline)
                        Text("zc.multitask.addApp.noApps".loc)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LCMultitaskAppPickerGrid(apps: apps, onPick: onPick)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 16)
                    }
                }
            }
            .navigationTitle("zc.multitask.addApp".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("lc.common.cancel".loc)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// The second half of an iPhone split screen while it waits for its app:
/// the apps that can open there, on a panel shaped like the app it waits
/// for, over the black the split screen is drawn on. After zContainer's
/// HomeSplitScreenPicker, geometry included (10pt divider gap, corners
/// rounded toward the first half by LCPhoneSplitCornerRadius).
@available(iOS 16.0, *)
struct LCMultitaskSplitPickerPanel: View {
    let apps: [LCAppModel]
    let isOpening: Bool
    let onPick: (LCAppModel) -> Void
    let onClose: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let panel = Self.secondHalf(of: size, ratio: LCWindowSnapManager.shared.phoneSplitRatio)
            ZStack(alignment: .topLeading) {
                Color.black
                VStack(spacing: 0) {
                    if isOpening {
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        header(stacksVertically: size.height >= size.width)
                        if apps.isEmpty {
                            Text("zc.splitScreen.noApps".loc)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LCMultitaskAppPickerGrid(apps: apps, onPick: onPick)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 12)
                            }
                        }
                    }
                }
                .frame(width: panel.width, height: panel.height, alignment: .top)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(Self.panelShape(stacksVertically: size.height >= size.width))
                .offset(x: panel.minX, y: panel.minY)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func header(stacksVertically: Bool) -> some View {
        ZStack {
            Text("zc.splitScreen.chooseApp".loc)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 44)
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Color.secondary.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("lc.common.cancel".loc)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        // Portrait: the panel starts at the divider, clear of the status
        // bar. Landscape: it runs the full height, under the status bar.
        .padding(.top, stacksVertically ? 18 : 54)
        .padding(.bottom, 12)
    }

    /// The split screen's second half as the divider stands: below the
    /// first half's share and the divider's gap, or right of them in
    /// landscape. The share is the manager's ratio, not always even —
    /// a split left waiting after its second app went away keeps the
    /// share it had.
    static func secondHalf(of size: CGSize, ratio: CGFloat) -> CGRect {
        let gap: CGFloat = 10
        if size.height >= size.width {
            let start = (size.height * ratio).rounded() + gap / 2
            return CGRect(x: 0, y: start, width: size.width, height: size.height - start)
        }
        let start = (size.width * ratio).rounded() + gap / 2
        return CGRect(x: start, y: 0, width: size.width - start, height: size.height)
    }

    private static func panelShape(stacksVertically: Bool) -> LCMultitaskPanelShape {
        LCMultitaskPanelShape(stacksVertically: stacksVertically, radius: LCPhoneSplitCornerRadius)
    }
}

/// Panel corners rounded only toward the divider. UnevenRoundedRectangle
/// needs a newer iOS than this panel's iOS 16 floor, so the same shape is
/// drawn with UIBezierPath, available since long before.
struct LCMultitaskPanelShape: Shape {
    let stacksVertically: Bool
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let corners: UIRectCorner = stacksVertically
            ? [.topLeft, .topRight]
            : [.topLeft, .bottomLeft]
        return Path(UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        ).cgPath)
    }
}
