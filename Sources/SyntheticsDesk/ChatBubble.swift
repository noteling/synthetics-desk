import DeskCore
import ImageIO
import SwiftUI

/// One message: who, when, what. Everyone is on the left, so long answers get the full width.
/// A message on its way uses the same row as one in the history, so nothing jumps when it arrives.
struct MessageRow<Content: View>: View {
    let avatar: Avatar
    let name: String
    var time: String?
    var fullTime: String?
    /// Off when the message above is from the same person moments before.
    var header = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if header { avatar } else { Color.clear.frame(width: avatar.size, height: 1) }
            VStack(alignment: .leading, spacing: 4) {
                if header {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(name).font(DeskStyle.name)
                        if let time {
                            Text(time).font(DeskStyle.small).foregroundStyle(DeskStyle.quiet).help(fullTime ?? "")
                        }
                    }
                }
                content()
            }
            .frame(maxWidth: 760, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.top, header ? 12 : 4)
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
    /// Written soon after the message above.
    var close = false
    /// The owner's latest message, the only one that says it was sent.
    var latest = false
    var person: ChatEmployee?
    let admin: () -> Void

    var viewportHeight: CGFloat = 0
    var active = false
    var observeReply = false
    var onViewed: () -> Void = {}

    private var mine: Bool { message.direction == .human }
    private var avatar: Avatar {
        if !mine, let person { return Avatar(person) }
        return .you
    }

    var body: some View {
        let clock = MessageClock()
        VStack(alignment: .leading, spacing: 0) {
            if let day {
                HStack(spacing: 12) {
                    VStack { Divider() }
                    Text(day).font(.system(size: 12, weight: .medium)).foregroundStyle(DeskStyle.quiet).fixedSize()
                    VStack { Divider() }
                }.padding(.top, 16).accessibilityElement(children: .combine)
            }
            MessageRow(avatar: avatar, name: mine ? "You" : name, time: clock.time(message.time),
                       fullTime: clock.full(message.time),
                       header: message.direction.turn(after: previous).header || day != nil || !close || newReply) {
                if newReply { Pill(text: "New", back: .accentColor, front: .white) }
                if let answered = message.answered {
                    Label { Text(verbatim: answered.line).lineLimit(2) } icon: { Image(systemName: "hand.raised.fill") }
                        .font(DeskStyle.small).foregroundStyle(DeskStyle.quiet)
                        .help(answered.line)
                }
                content.background { if observeReply { watcher } }
                if let status {
                    Text(status).font(DeskStyle.small)
                        .foregroundStyle(message.receipt == .failed ? DeskStyle.bad : DeskStyle.quiet)
                }
                switch message.kind {
                case .question: Button("Check Admin → Needs you") { admin() }
                case .approval: Text("This needs your approval, which Desk can’t give. Reply where it was sent to you, for example in Telegram.").font(DeskStyle.small)
                case .attachment, .message: EmptyView()
                }
            }
        }
    }

    private var status: String? {
        guard !mine else { return latest ? "Sent" : nil }
        return message.receipt == .failed ? "Only shown here. Sending it to your other apps failed." : nil
    }

    private var content: some View {
        VStack(alignment: .leading) {
            if !message.words.isEmpty { MessageBody(text: message.words) }
            if let media = message.media, let desk, let target = desk.destination {
                MediaView(desk: desk, target: target, row: message, media: media,
                          viewportHeight: viewportHeight)
                    .id(media).id(target)
            } else if message.mediaUnavailable || message.kind == .attachment {
                Text("This file can’t be shown.").font(DeskStyle.text).foregroundStyle(DeskStyle.quiet)
            }
        }
    }

    // A day line or a name alone isn't a viewed reply.
    private var watcher: some View {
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

private struct MediaView: View {
    let desk: DeskSession
    let target: DeskSession.Destination
    let row: ChatMessage
    let media: Media
    let viewportHeight: CGFloat

    // Leave room for the name, the file's own line, transcript padding and the
    // previous message. Reserve the same space before and after the async download:
    // growing a row under a bottom anchor scrolls the history away.
    private var thumbnailHeight: CGFloat { min(240, max(36, viewportHeight - 146)) }
    private var isImage: Bool { ["image/png", "image/jpeg"].contains(media.mime) }

    // Every loaded row exists at once, so a picture waits until it is within a screen of being seen.
    @State private var near = false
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
        .background {
            if isImage && !near {
                GeometryReader { place in
                    let frame = place.frame(in: .named("timeline"))
                    Color.clear.onChange(of: viewportHeight > 0 && frame.maxY > -viewportHeight &&
                                             frame.minY < viewportHeight * 2, initial: true) { _, close in
                        if close { near = true }
                    }
                }
            }
        }
        .task(id: near) {
            guard isImage, near, preview == nil else { return }
            let file = await desk.download(row, at: target)
            guard !Task.isCancelled else { return }
            preview = file.flatMap { Self.thumbnail($0.bytes) }
            if preview == nil { notice = "Image unavailable" }
        }
    }

    /// Small enough to keep for every picture in a long chat. Save As still writes the original.
    private static func thumbnail(_ bytes: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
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
