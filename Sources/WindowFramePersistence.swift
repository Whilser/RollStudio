import SwiftUI
import AppKit

struct WindowFramePersistence: NSViewRepresentable {
    func makeNSView(context:Context) -> FrameView { FrameView() }
    func updateNSView(_ view:FrameView,context:Context) {}

    final class FrameView: NSView {
        private weak var configuredWindow:NSWindow?
        private static let autosaveName="RollStudio.EditorWindow"

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, configuredWindow !== window else { return }
            configuredWindow=window
            if window.setFrameAutosaveName(Self.autosaveName) {
                window.setFrameUsingName(Self.autosaveName)
            }
        }
    }
}
