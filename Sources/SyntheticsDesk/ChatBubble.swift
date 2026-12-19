import DeskCore
import SwiftUI

struct ChatBubble: View {
    let message: ChatMessage
    let previous: ChatMessage.Direction?
    let next: ChatMessage.Direction?
    let name: String
    let newReply: Bool
    let admin: () -> Void

    var viewportHeight: CGFloat = 0
    var active = false
    var observeReply = false
    var onViewed: () -> Void = {}

    var body: some View {
        let turn = message.direction.turn(after: previous)
        VStack(spacing: 0) {
            if turn.divider {
                Divider().padding(.vertical, 10)
            }
            HStack(spacing: 0) {
                if turn.right { Spacer(minLength: 36) }
                VStack(alignment: turn.right ? .trailing : .leading, spacing: 5) {
                    if turn.header {
                        HStack(alignment: .firstTextBaseline) {
                            Text(turn.right ? "You" : name).font(.headline)
                            Text(message.time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if newReply {
                        Text("New reply").font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).background(.quaternary, in: Capsule())
                    }
                    MessageBody(text: message.text)
                        // A divider or sender header alone isn't a viewed reply.
                        .background {
                            if observeReply {
                                GeometryReader { row in
                                    let frame = row.frame(in: .named("timeline"))
                                    let visible = viewportHeight > 0 && frame.height > 0 &&
                                        frame.maxY > 0 && frame.minY < viewportHeight
                                    Color.clear.onChange(of: visible && active, initial: true) { _, showing in
                                        if showing { onViewed() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(turn.right ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 12))
                    if message.receipt.visible(from: message.direction, next: next) {
                        Text("\(message.channel) · \(message.receipt.rawValue)")
                            .font(.caption).foregroundStyle(.secondary)
                            .help(message.time)
                    }
                    switch message.kind {
                    case .question: Button("Check Admin → Needs you") { admin() }
                    case .approval: Text("Approval · Use the web desk.")
                    case .attachment: Text("Media unavailable")
                    case .message: EmptyView()
                    }
                }
                if !turn.right { Spacer(minLength: 36) }
            }
        }
    }
}
