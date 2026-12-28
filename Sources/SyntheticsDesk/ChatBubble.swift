import DeskCore
import SwiftUI

// Local sends and history use identical chrome through acknowledgement.
extension View {
    func messageSurface(outgoing: Bool) -> some View {
        padding(.horizontal, 16).padding(.vertical, 8)
            .background(outgoing ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct ChatBubble: View {
    let desk: DeskSession?
    let message: ChatMessage
    let previous: ChatMessage.Direction?
    let next: ChatMessage.Direction?
    let name: String
    let newReply: Bool
    /// Set on the first message of a day.
    var day: String?
    let admin: () -> Void

    var viewportHeight: CGFloat = 0
    var active = false
    var observeReply = false
    var onViewed: () -> Void = {}

    var body: some View {
        let turn = message.direction.turn(after: previous)
        VStack(spacing: 0) {
            if let day {
                HStack {
                    VStack { Divider() }
                    Text(day).font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
                    VStack { Divider() }
                }.padding(.vertical, 8).accessibilityElement(children: .combine)
            } else if turn.divider {
                Divider().padding(.vertical, 8)
            }
            HStack(spacing: 0) {
                if turn.right { Spacer(minLength: 36) }
                VStack(alignment: turn.right ? .trailing : .leading, spacing: 4) {
                    if turn.header || day != nil {
                        HStack(alignment: .firstTextBaseline) {
                            Text(turn.right ? "You" : name).font(.callout.weight(.semibold))
                            if let time = MessageClock().time(message.time) {
                                Text(time).font(.caption2).foregroundStyle(.secondary)
                                    .help(MessageClock().full(message.time) ?? "")
                            }
                        }
                    }
                    if newReply {
                        Text("New reply").font(.caption2).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).background(.quaternary, in: Capsule())
                    }
                    VStack(alignment: .leading) {
                        if !message.text.isEmpty { MessageBody(text: message.text) }
                        if let media = message.media, let desk, let target = desk.destination {
                            MediaView(desk: desk, target: target, row: message, media: media,
                                      viewportHeight: viewportHeight)
                                .id(media).id(target)
                        } else if message.mediaUnavailable || message.kind == .attachment {
                            Text("Media unavailable")
                        }
                    }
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
                        .messageSurface(outgoing: turn.right)
                    if message.receipt.visible(from: message.direction, next: next) {
                        Text("\(message.channel) · \(message.receipt.rawValue)")
                            .font(.caption2).foregroundStyle(.secondary)
                            .help(MessageClock().full(message.time) ?? "")
                    }
                    switch message.kind {
                    case .question: Button("Check Admin → Needs you") { admin() }
                    case .approval: Text("Approval · Use the web desk.")
                    case .attachment, .message: EmptyView()
                    }
                }
                if !turn.right { Spacer(minLength: 36) }
            }
        }
    }
}

private struct MediaView: View {
    let desk: DeskSession
    let target: DeskSession.Destination
    let row: ChatMessage
    let media: Media
    let viewportHeight: CGFloat

    // Leave room for bubble chrome, transcript padding and the previous
    // message. Reserve the same space before and after the async download:
    // growing a row under a bottom anchor scrolls the history away.
    private var thumbnailHeight: CGFloat { min(220, max(36, viewportHeight - 174)) }
    private var isImage: Bool { ["image/png", "image/jpeg"].contains(media.mime) }

    @State private var preview: NSImage?
    @State private var notice: String?
    @State private var confirmingRemoval = false
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading) {
            if isImage {
                ZStack {
                    if let preview {
                        Image(nsImage: preview).resizable().scaledToFit()
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 320)
                .frame(height: thumbnailHeight)
            }
            HStack {
                Text(media.name).lineLimit(1).truncationMode(.middle)
                Text(media.size.formatted(.byteCount(style: .file)))
                Button("Save As…") { Task { await save() } }.disabled(saving)
                if row.direction == .human && (row.kind == .message || row.kind == .attachment) {
                    Button("Remove…") { confirmingRemoval = true }
                        .disabled(saving || desk.busy)
                        .alert("Remove this file?", isPresented: $confirmingRemoval) {
                            Button("Cancel", role: .cancel) {}
                            Button("Remove file", role: .destructive) {
                                Task {
                                    if !(await desk.removeFile(row, at: target)) {
                                        notice = "Couldn’t confirm removal. Reopen this chat to check."
                                    }
                                }
                            }
                        } message: {
                            Text("Removing this file from chat leaves copies in the employee’s workspace. It can’t undo what the employee already read or sent to the model.")
                        }
                }
            }
            if let notice { Text(notice).foregroundStyle(.secondary) }
        }
        .font(.callout)
        .task {
            guard isImage else { return }
            let file = await desk.download(row, at: target)
            guard !Task.isCancelled else { return }
            preview = file.flatMap { NSImage(data: $0.bytes) }
            if preview == nil { notice = "Image unavailable" }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        guard let file = await desk.download(row, at: target) else {
            notice = "File unavailable"
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        guard panel.runModal() == .OK, let url = panel.url, desk.currentFile(row, at: target) else { return }
        do {
            try file.bytes.write(to: url, options: .atomic)
            notice = "Saved"
        } catch {
            notice = "Couldn’t save this file."
        }
    }
}
