import AppKit
import SwiftUI

/// A zero-size, read-only probe that lives *inside* the detail page's scrolling
/// content, so it can reach the backing `NSScrollView` through
/// `enclosingScrollView` and trace insets, clip-view origin and document size.
///
/// SwiftUI never exposes those, and they are what separated "AppKit added an
/// inset" from "the scroll view is parked above its content" from "SwiftUI laid
/// the content out low" when the page was sliding down on Monterey.
///
/// It changes nothing and is only attached when `PlayerGeometryDebug.isEnabled`.
struct DetailScrollGeometry: NSViewRepresentable {
    /// Distinguishes probes at different depths in the same page.
    var label = "content"

    func makeNSView(context: Context) -> DetailScrollGeometryView {
        let view = DetailScrollGeometryView(frame: .zero)
        view.label = label
        return view
    }

    func updateNSView(_ nsView: DetailScrollGeometryView, context: Context) {
        nsView.label = label
        // Read after AppKit has settled this pass, so the probe reports where
        // SwiftUI actually put the content rather than where it is headed.
        nsView.scheduleRefresh()
    }

    static func dismantleNSView(_ nsView: DetailScrollGeometryView, coordinator: Void) {
        nsView.stopObserving()
    }
}

final class DetailScrollGeometryView: NSView {
    var label = "content"
    private weak var observedScrollView: NSScrollView?
    private var refreshScheduled = false

    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            if self.observedScrollView == nil { self.startObserving() }
            self.apply()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        startObserving()
        apply()
    }

    override func layout() {
        super.layout()
        if observedScrollView == nil { startObserving() }
        apply()
    }

    func stopObserving() {
        NotificationCenter.default.removeObserver(self)
        observedScrollView = nil
    }

    private func startObserving() {
        stopObserving()
        guard window != nil, let scrollView = enclosingScrollView else { return }
        observedScrollView = scrollView

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollGeometryChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        if let documentView = scrollView.documentView {
            documentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollGeometryChanged),
                name: NSView.frameDidChangeNotification,
                object: documentView
            )
        }
    }

    @objc private func scrollGeometryChanged() {
        apply()
    }

    private func apply() {
        guard let scrollView = observedScrollView ?? enclosingScrollView else { return }
        PlayerGeometryDebug.logScroll(scrollView, contentTop: self, label: label)
    }
}
