import SwiftUI
import AppKit

struct WindowFramePersistence: NSViewRepresentable {
    let onPreviewShortcut: () -> Bool

    func makeNSView(context:Context) -> FrameView { FrameView() }
    func updateNSView(_ view:FrameView,context:Context) {
        view.onPreviewShortcut=onPreviewShortcut
    }
    static func dismantleNSView(_ view:FrameView,coordinator:()) {
        view.removePreviewMonitor()
    }

    final class FrameView: NSView {
        var onPreviewShortcut: (() -> Bool)?
        private var previewMonitor: Any?
        private weak var configuredWindow:NSWindow?
        private static let autosaveName="RollStudio.EditorWindow"

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removePreviewMonitor()
            guard let window else{return}
            if configuredWindow !== window {
                configuredWindow=window
                if window.setFrameAutosaveName(Self.autosaveName) {
                    window.setFrameUsingName(Self.autosaveName)
                }
            }
            previewMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
                guard let self, let window=self.window, event.window === window,
                      window.attachedSheet == nil, !(window.firstResponder is NSTextView),
                      event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
                      event.charactersIgnoringModifiers == " " else{return event}
                if event.isARepeat {return nil}
                return self.onPreviewShortcut?() == true ? nil : event
            }
        }

        func removePreviewMonitor() {
            if let previewMonitor {
                NSEvent.removeMonitor(previewMonitor)
                self.previewMonitor=nil
            }
        }
    }
}
