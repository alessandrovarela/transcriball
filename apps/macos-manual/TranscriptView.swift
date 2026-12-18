import SwiftUI
import AppKit

struct TranscriptView: View {
    let text: String
    let active: Bool
    @State private var following: Bool

    init(text: String, active: Bool) {
        self.text = text; self.active = active
        _following = State(initialValue: active)
    }
    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TranscriptTextView(text: text, following: $following)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            if active && !following {
                Button { following = true } label: {
                    Label(L("Acompanhar transcrição"), systemImage: "arrow.down.to.line")
                }.help(L("Voltar ao trecho mais recente e acompanhar as atualizações."))
            }
        }
    }
}

// Bounds notifications distinguish user scrolling from our synchronous text/layout
// updates. Adding text must never itself switch off following or move a paused reader.
struct TranscriptTextView: NSViewRepresentable {
    let text: String
    @Binding var following: Bool

    func makeCoordinator() -> Coordinator { Coordinator(following: $following) }
    func makeNSView(context: Context) -> TranscriptScrollView {
        let scroll = TranscriptScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = true; scroll.backgroundColor = .textBackgroundColor
        let view = NSTextView(frame: .zero)
        view.isEditable = false; view.isSelectable = true; view.isRichText = false
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textColor = .labelColor; view.drawsBackground = false
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.isVerticallyResizable = true; view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.setAccessibilityLabel(L("Transcrição"))
        scroll.documentView = view
        context.coordinator.attach(scroll)
        return scroll
    }
    func updateNSView(_ scroll: TranscriptScrollView, context: Context) {
        context.coordinator.update(text: text, follow: following)
    }
    static func dismantleNSView(_ scroll: TranscriptScrollView, coordinator: Coordinator) { coordinator.detach() }

    final class Coordinator {
        private var binding: Binding<Bool>
        private weak var scroll: TranscriptScrollView?
        private var observer: NSObjectProtocol?
        private var changing = false
        private var following: Bool
        private var requestedFollowing: Bool
        private var viewport = NSSize.zero
        init(following: Binding<Bool>) {
            binding = following; self.following = following.wrappedValue
            requestedFollowing = following.wrappedValue
        }
        func attach(_ scroll: TranscriptScrollView) {
            self.scroll = scroll
            scroll.contentView.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView, queue: .main) { [weak self] _ in self?.scrolled() }
            scroll.didLayout = { [weak self] in self?.layout() }
        }
        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil; scroll?.didLayout = nil
        }
        deinit { detach() }
        private func scrolled() {
            guard !changing, let scroll, let view = scroll.documentView,
                  scroll.contentView.bounds.size == viewport else { return }
            let atBottom = scroll.contentView.bounds.maxY >= view.frame.height - 24
            guard atBottom != following else { return }
            following = atBottom
            // Do not publish a SwiftUI binding during an AppKit layout callback.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.following == atBottom else { return }
                self.binding.wrappedValue = atBottom
            }
        }
        func update(text: String, follow: Bool) {
            guard let view = scroll?.documentView as? NSTextView else { return }
            changing = true
            let origin = scroll?.contentView.bounds.origin
            let selection = view.selectedRange()
            if view.string != text {
                view.string = text
                let length = (text as NSString).length
                let start = min(selection.location, length)
                view.setSelectedRange(NSRange(location: start, length: min(selection.length, length-start)))
            }
            if follow != requestedFollowing { following = follow; requestedFollowing = follow }
            changing = false
            layout(preserving: origin)
        }
        private func layout(preserving position: NSPoint? = nil) {
            guard !changing, let scroll, let view = scroll.documentView as? NSTextView,
                  let container = view.textContainer, let manager = view.layoutManager else { return }
            changing = true; defer { changing = false }
            let origin = position ?? scroll.contentView.bounds.origin
            viewport = scroll.contentView.bounds.size
            if view.frame.width != viewport.width { view.setFrameSize(NSSize(width: viewport.width, height: view.frame.height)) }
            manager.ensureLayout(for: container)
            let textHeight = max(manager.usedRect(for: container).height, manager.extraLineFragmentRect.maxY)
            let height = max(viewport.height, textHeight + view.textContainerInset.height*2)
            if view.frame.height != height { view.setFrameSize(NSSize(width: viewport.width, height: height)) }
            let y = following ? height-viewport.height : min(origin.y, max(0, height-viewport.height))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

final class TranscriptScrollView: NSScrollView {
    var didLayout: (() -> Void)?
    override func layout() { super.layout(); didLayout?() }
}
