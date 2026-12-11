import AppKit
import SwiftUI

struct WindowIconInstaller: NSViewRepresentable {
    let iconStyle: AppIconStyle

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.isHidden = true
        configureWindow(from: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        configureWindow(from: nsView)
    }

    private func configureWindow(from view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            AppIconProvider.installAsWindowIcon(style: iconStyle, for: window)

            // Transparent window so macOS 26 native frosted Liquid Glass (.regular) refracts cleanly
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true

            if let contentView = window.contentView {
                contentView.wantsLayer = true
                contentView.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}
