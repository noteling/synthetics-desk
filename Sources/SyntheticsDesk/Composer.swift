import DeskCore
import SwiftUI

struct MessageBody: View {
    private final class Rendered { let text: AttributedString; init(_ text: AttributedString) { self.text = text } }
    @MainActor private static let cache = {
        let cache = NSCache<NSString, Rendered>()
        cache.countLimit = 300
        return cache
    }()

    let text: String

    /// A message never changes, so it is read once, not each time the chat is drawn.
    private var rendered: AttributedString {
        if let known = Self.cache.object(forKey: text as NSString) { return known.text }
        let new = Rendered(Markdown.render(text))
        Self.cache.setObject(new, forKey: text as NSString)
        return new.text
    }

    var body: some View {
        Text(rendered).font(DeskStyle.text).lineSpacing(3).textSelection(.enabled)
    }
}

final class DraftView: NSTextView {
    var changed: (String) -> Void = { _ in }
    var send: () -> Void = {}
    var pasteAttachment: (NSPasteboard) -> Bool = { _ in false }

    override func paste(_ sender: Any?) {
        if !pasteAttachment(.general) { super.paste(sender) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)),
           NSPasteboard.general.availableType(from: [.fileURL, .png, .init("public.jpeg")]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    private let localUndo = UndoManager()
    override var undoManager: UndoManager? { localUndo }

    override func didChangeText() {
        super.didChangeText()
        changed(string)
    }

    private func apply(_ action: ComposerAction) {
        switch action {
        case .send: send()
        case .inputMethod: break
        case let .replace(range, replacement, selected):
            insertText(replacement, replacementRange: range)
            setSelectedRange(selected)
            scrollRangeToVisible(selected)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // AppKit offers Command combinations here first, and may never call keyDown for them.
        if window?.firstResponder === self, modifiers == .command, Self.isReturn(event), !hasMarkedText() {
            enter(event)
            return true
        }
        if window?.firstResponder === self, !hasMarkedText(), modifiers == .command,
           let key = event.charactersIgnoringModifiers, key == "b" || key == "i" {
            apply(Markdown.wrap(string, selection: selectedRange(), marker: key == "b" ? "**" : "*"))
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard Self.isReturn(event) else { return super.keyDown(with: event) }
        enter(event)
    }

    private static func isReturn(_ event: NSEvent) -> Bool { event.keyCode == 36 || event.keyCode == 76 }

    private func enter(_ event: NSEvent) {
        let action = Markdown.enter(string, selection: selectedRange(),
                                    shift: event.modifierFlags.contains(.shift),
                                    command: event.modifierFlags.contains(.command), marked: hasMarkedText())
        if action == .inputMethod { return super.keyDown(with: event) }
        apply(action)
    }
}

struct Composer: NSViewRepresentable {
    @Binding var text: String
    let maximum: CGFloat
    let pasteAttachment: (NSPasteboard) -> Bool
    let send: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = DraftView()
        view.isRichText = false
        view.drawsBackground = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.font = .systemFont(ofSize: 14)
        view.textContainerInset = NSSize(width: 4, height: 8)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel("Message")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? DraftView else { return }
        view.changed = { text = $0 }
        view.send = send
        view.pasteAttachment = pasteAttachment
        if !view.hasMarkedText(), view.string != text {
            view.string = text
            view.undoManager?.removeAllActions()
            view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = NSSize(width: max(1, width - 34), height: CGFloat.greatestFiniteMagnitude)
        let bounds = (text + " " as NSString).boundingRect(with: size,
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: 14)])
        return CGSize(width: width, height: max(34, min(maximum, ceil(bounds.height) + 18)))
    }
}
