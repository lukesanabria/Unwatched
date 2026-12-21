//
//  AppUpdateView.swift
//  UnwatchedShared
//
//  Full-screen "A new version of WuTube is ready" screen. The strings are English only on
//  purpose: WuTube's testers read English and the screen must not depend on the string catalog.
//

import SwiftUI

// Not on watchOS: the framework is built for the Watch app too, which has no TestFlight flow.
#if !os(watchOS)

public struct AppUpdateView: View {
    let checker: AppUpdateChecker
    @Environment(\.openURL) private var openURL
    #if os(tvOS)
    @FocusState private var laterFocused: Bool
    #endif

    public init(checker: AppUpdateChecker = .shared) {
        self.checker = checker
    }

    private var info: AppUpdateInfo? { checker.available }

    public var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(spacing: spacing) {
                    Image("WuTubeUpdateIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                        .clipShape(.rect(cornerRadius: iconSize * 0.22, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                        .accessibilityHidden(true)

                    VStack(spacing: 12) {
                        Text(verbatim: "A new version of WuTube is ready")
                            .font(titleFont)
                            .multilineTextAlignment(.center)
                        if let versionLine {
                            Text(verbatim: versionLine)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let message = info?.message, !message.isEmpty {
                        Text(verbatim: message)
                            .font(.body)
                            .multilineTextAlignment(.center)
                    }

                    steps

                    buttons
                }
                .padding(padding)
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        #if os(tvOS)
        .onAppear { laterFocused = true }
        .onExitCommand {
            // Menu on the Siri Remote: same as "Later" unless the update is required.
            if !checker.isRequired { checker.snooze() }
        }
        #endif
    }

    private var versionLine: String? {
        guard let info else { return nil }
        let installed = "\(AppUpdateChecker.installedVersion) (\(AppUpdateChecker.installedBuild))"
        let latest = "\(info.version ?? AppUpdateChecker.installedVersion) (\(info.build))"
        return "You have \(installed). The new one is \(latest)."
    }

    @ViewBuilder
    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(tvOS)
            step(1, "Press the TV button on the remote to go to the Home Screen.")
            step(2, "Open the TestFlight app.")
            step(3, "Select WuTube, then Update.")
            step(4, "Open WuTube again.")
            #elseif os(macOS)
            step(1, "Click Open TestFlight below (or open the TestFlight app).")
            step(2, "Click Update next to WuTube.")
            step(3, "Open WuTube again.")
            #else
            step(1, "Tap Open TestFlight below (or open the TestFlight app).")
            step(2, "Tap Update next to WuTube.")
            step(3, "Open WuTube again.")
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding / 2)
        .background(.thinMaterial, in: .rect(cornerRadius: 20, style: .continuous))
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(number).")
                .fontWeight(.semibold)
                .monospacedDigit()
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        VStack(spacing: 16) {
            #if !os(tvOS)
            Button {
                openTestFlight()
            } label: {
                Text(verbatim: "Open TestFlight")
                    .frame(maxWidth: 320)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            #endif

            if checker.isRequired {
                Text(verbatim: "This update is required to keep using WuTube.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Button {
                    checker.snooze()
                } label: {
                    Text(verbatim: "Later")
                        .frame(maxWidth: 320)
                }
                #if os(tvOS)
                .focused($laterFocused)
                #else
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                #endif
            }
        }
    }

    private func openTestFlight() {
        let appPage = info?.appStoreId.flatMap {
            URL(string: "itms-beta://beta.itunes.apple.com/v1/app/\($0)")
        }
        let fallback = URL(string: "itms-beta://")!
        openURL(appPage ?? fallback) { accepted in
            if !accepted, appPage != nil {
                openURL(fallback)
            }
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [
                Color(red: 0.94, green: 0.90, blue: 0.78),
                Color(red: 0.62, green: 0.74, blue: 0.56)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .overlay(.regularMaterial)
        .ignoresSafeArea()
    }

    #if os(tvOS)
    private let iconSize: CGFloat = 220
    private let spacing: CGFloat = 40
    private let padding: CGFloat = 60
    private let maxWidth: CGFloat = 1100
    private let titleFont: Font = .title2.bold()
    #else
    private let iconSize: CGFloat = 120
    private let spacing: CGFloat = 24
    private let padding: CGFloat = 28
    private let maxWidth: CGFloat = 560
    private let titleFont: Font = .title.bold()
    #endif
}

private struct AppUpdateCoverModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    private var checker: AppUpdateChecker { .shared }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { checker.isPresented },
            set: { checker.isPresented = $0 }
        )
    }

    func body(content: Content) -> some View {
        content
            .task {
                await checker.check(launch: true)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await checker.check() }
            }
            #if os(macOS)
            .overlay {
                if checker.isPresented {
                    AppUpdateView(checker: checker)
                        .transition(.opacity)
                }
            }
            .animation(.default, value: checker.isPresented)
            #else
            .fullScreenCover(isPresented: isPresented, onDismiss: {
                checker.didDismiss()
            }, content: {
                AppUpdateView(checker: checker)
                    .interactiveDismissDisabled(checker.isRequired)
            })
            #endif
    }
}

public extension View {
    /// Checks for a newer TestFlight build on launch and on returning to the foreground, and
    /// covers the app with `AppUpdateView` when there is one. Attach once, to the root view.
    func appUpdateCover() -> some View {
        modifier(AppUpdateCoverModifier())
    }
}

/// Settings row: shows the installed build, checks right away, and can preview the screen.
public struct AppUpdateSettingsRow: View {
    private var checker: AppUpdateChecker { .shared }

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await checker.check(force: true) }
            } label: {
                HStack {
                    Label {
                        Text(verbatim: "Check for WuTube Update")
                    } icon: {
                        Image(systemName: "arrow.down.app")
                    }
                    Spacer()
                    if checker.isChecking {
                        ProgressView()
                    }
                }
                .contentShape(.rect)
            }
            #if os(tvOS)
            Button {
                checker.showPreview()
            } label: {
                Label {
                    Text(verbatim: "Preview Update Screen")
                } icon: {
                    Image(systemName: "eye")
                }
            }
            #endif
            Text(verbatim: statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        #if !os(tvOS)
        .contextMenu {
            Button {
                checker.showPreview()
            } label: {
                Text(verbatim: "Preview Update Screen")
            }
        }
        #endif
    }

    private var statusText: String {
        let installed = "WuTube \(AppUpdateChecker.installedVersion) (\(AppUpdateChecker.installedBuild))"
        if checker.lastCheckFailed {
            return "\(installed). Couldn't reach GitHub to check."
        }
        guard let latest = checker.latestKnown else { return installed }
        if latest.build > AppUpdateChecker.installedBuild {
            return "\(installed). Build \(latest.build) is ready in TestFlight."
        }
        return "\(installed). This is the newest build."
    }
}
#endif
