import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("iconStylePreference") private var iconStylePreferenceRaw = IconStylePreference.automatic.rawValue
    @EnvironmentObject private var store: DownloadStore

    private var iconStylePreference: IconStylePreference {
        IconStylePreference(rawValue: iconStylePreferenceRaw) ?? .automatic
    }

    private var iconStyle: AppIconStyle {
        iconStylePreference.resolved(isDarkMode: colorScheme == .dark)
    }

    var body: some View {
        ZStack {
            WindowIconInstaller(iconStyle: iconStyle)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)

            // Exact original layout: Header -> Options Panel -> Download Button + Status -> Log
            VStack(alignment: .leading, spacing: 22) {
                HeaderView(iconStyle: iconStyle)

                FrostedInsetPanel(cornerRadius: BDLGRadius.xl) {
                    VStack(alignment: .leading, spacing: 16) {
                        LinkInputView(url: $store.videoURL)

                        DownloadOptionsView(
                            outputDirectory: store.outputDirectory,
                            quality: $store.quality,
                            iconStylePreference: Binding(
                                get: { iconStylePreference },
                                set: { iconStylePreferenceRaw = $0.rawValue }
                            ),
                            useChromeCookies: $store.useChromeCookies,
                            chooseOutputDirectory: store.chooseOutputDirectory
                        )
                    }
                    .padding(16)
                }

                HStack(spacing: 14) {
                    FrostedPrimaryButton(
                        title: store.state.isRunning ? "下载中..." : "下载视频",
                        systemImage: "arrow.down.circle.fill",
                        isDisabled: !store.canDownload,
                        action: store.download
                    )

                    StatusView(state: store.state)

                    Spacer()
                }

                LogView(text: store.logText)
            }
            .padding(.horizontal, 28)
            .padding(.top, 42)
            .padding(.bottom, 26)
        }
        .frostedLiquidGlassWindowShell(
            cornerRadius: BDLGRadius.xxxxl,
            feather: FrostedFeatherParameters(
                startOpacityLight: 0.54,
                floorOpacityLight: 0.04,
                startOpacityDark: 0.44,
                floorOpacityDark: 0.04,
                anchorLength: 0.16,
                featherLength: 0.68,
                curvePower: 1.55
            )
        )
        .onAppear {
            AppIconProvider.installAsApplicationIcon(style: iconStyle)
        }
        .onChange(of: colorScheme) { newValue in
            let isDarkMode = newValue == .dark
            AppIconProvider.installAsApplicationIcon(style: iconStylePreference.resolved(isDarkMode: isDarkMode))
        }
        .onChange(of: iconStylePreferenceRaw) { _ in
            AppIconProvider.installAsApplicationIcon(style: iconStyle)
        }
    }
}

// MARK: - Header (Original Layout)

private struct HeaderView: View {
    let iconStyle: AppIconStyle

    var body: some View {
        HStack(spacing: 16) {
            Image(nsImage: AppIconProvider.image(style: iconStyle))
                .resizable()
                .frame(width: 68, height: 68)
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)

            VStack(alignment: .leading, spacing: 6) {
                Text("Bilidown Mac")
                    .font(.largeTitle.bold())
                Text("输入 B 站链接，选择保存位置和清晰度，然后下载为 MP4。")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Link Input (Original Layout)

private struct LinkInputView: View {
    @Binding var url: String
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BDLGRadius.sm, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            Text("视频链接")
                .font(.headline)

            TextField("https://www.bilibili.com/video/BV...", text: $url)
                .textFieldStyle(.plain)
                .font(.system(size: 14, design: .monospaced))
                .focused($isFocused)
                .padding(.horizontal, 12)
                .frame(height: BDLGControlHeight.md)
                .background(
                    shape.fill(colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.62))
                )
                .overlay {
                    shape.strokeBorder(
                        isFocused
                            ? Color.accentColor.opacity(0.70)
                            : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)),
                        lineWidth: isFocused ? 1.25 : 0.5
                    )
                }
        }
    }
}

// MARK: - Download Options (Original Layout)

private struct DownloadOptionsView: View {
    let outputDirectory: URL
    @Binding var quality: DownloadQuality
    @Binding var iconStylePreference: IconStylePreference
    @Binding var useChromeCookies: Bool
    let chooseOutputDirectory: () -> Void

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                Text("保存位置")
                    .font(.headline)

                HStack(spacing: 10) {
                    Text(outputDirectory.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    FrostedSecondaryButton(title: "选择文件夹", action: chooseOutputDirectory)
                }
            }

            GridRow {
                Text("清晰度")
                    .font(.headline)

                FrostedSegmentedControl(
                    options: DownloadQuality.allCases,
                    selection: $quality,
                    label: { $0.label }
                )
                .frame(maxWidth: 360)
            }

            GridRow {
                Text("")
                Toggle("使用 Chrome Cookie（登录后可下载更高清晰度）", isOn: $useChromeCookies)
                    .toggleStyle(.checkbox)
                    .foregroundStyle(.secondary)
            }

            GridRow {
                Text("App 图标")
                    .font(.headline)

                FrostedSegmentedControl(
                    options: IconStylePreference.allCases,
                    selection: $iconStylePreference,
                    label: { $0.label }
                )
                .frame(maxWidth: 360)
            }
        }
    }
}

// MARK: - Status View (Original Layout)

private struct StatusView: View {
    let state: DownloadState

    var body: some View {
        switch state {
        case .idle:
            Text("准备就绪")
                .foregroundStyle(.secondary)
        case .running:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在调用下载器")
                    .foregroundStyle(.secondary)
            }
        case .succeeded(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .lineLimit(1)
                .truncationMode(.middle)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Log View (Original Layout)

private struct LogView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("日志")
                .font(.headline)

            FrostedInsetPanel(cornerRadius: BDLGRadius.lg, moreTransparent: true) {
                ScrollView {
                    Text(text.isEmpty ? "下载日志会显示在这里。" : text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(text.isEmpty ? .tertiary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
            }
            .frame(minHeight: 140)
        }
    }
}
