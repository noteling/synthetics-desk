import DeskCore
import SwiftUI
import UniformTypeIdentifiers

struct AttachmentComposer: View {
    let desk: DeskSession
    let target: DeskSession.Destination
    let maximum: CGFloat
    @State private var loading = false
    @State private var notice: String?
    @State private var confirmCapture = false
    @State private var denied = false
    @State private var active = true

    private var file: DraftFile? { desk.file(at: target) }

    var body: some View {
        VStack(alignment: .leading) {
            if loading { Text("Preparing attachment…").font(.caption) }
            if let notice { Text(notice).font(.caption).foregroundStyle(.orange) }
            if let file {
                HStack {
                    if file.mime.hasPrefix("image/"), let image = NSImage(data: file.bytes) {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 80)
                    } else {
                        Image(systemName: "doc")
                    }
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    Text(file.bytes.count.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
                    Button("Remove") { desk.attach(nil, at: target); notice = nil }.disabled(loading)
                }.font(.callout)
            }
            HStack {
                VStack {
                    Button(action: choose) { Image(systemName: "paperclip") }
                        .help("Attach or replace a file · up to 10 MiB")
                    Button { confirmCapture = true } label: { Image(systemName: "camera.viewfinder") }
                        .help("Capture a region")
                        .alert("Capture a region?", isPresented: $confirmCapture) {
                            Button("Cancel", role: .cancel) {}
                            Button("Capture") { capture() }
                        } message: {
                            Text("Desk needs Screen Recording permission to preview your selection. Nothing uploads until Send.")
                        }
                }.disabled(loading)
                Composer(text: Binding(
                    get: { desk.draft(at: target) },
                    set: { desk.edit($0, at: target) }
                ), maximum: maximum, pasteAttachment: paste, send: send)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .help("Return sends · In a list, Return adds an item and ⌘Return sends · Shift-Return adds a line · ⌘B bold · ⌘I italic")
                Button("Send", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(loading || !desk.canCompose || !ChatSubmission.allowed(desk.draft(at: target), file: file))
            }
        }.padding()
        .onDrop(of: [.fileURL, .png, .jpeg], isTargeted: nil, perform: drop)
        .onDisappear { active = false }
        .onAppear { active = true }
    }

    private func send() {
        guard !loading, (NSApp.keyWindow?.firstResponder as? DraftView)?.hasMarkedText() != true else { return }
        notice = nil
        Task { await desk.compose(target) }
    }

    private func prepare(_ read: @escaping @Sendable () throws -> DraftFile?) {
        guard !loading else { return }
        loading = true
        notice = nil
        Task {
            defer { loading = false }
            do {
                if let snapshot = try await Task.detached(operation: read).value, active {
                    desk.attach(snapshot, at: target)
                }
            } catch {
                notice = error.localizedDescription
                if active { desk.attach(nil, at: target) }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        if panel.runModal() == .OK, let url = panel.url {
            prepare { try DraftFile(local: url) }
        }
    }

    private func paste(_ board: NSPasteboard) -> Bool {
        guard let type = board.availableType(from: [.fileURL, .png, .init("public.jpeg")]) else { return false }
        ingest(board.data(forType: type), type.rawValue)
        return true
    }

    private func ingest(_ data: Data?, _ type: String) {
        prepare {
            guard let data else { throw CocoaError(.fileReadUnknown) }
            if type == UTType.fileURL.identifier {
                guard let url = URL(dataRepresentation: data, relativeTo: nil) else { throw CocoaError(.fileReadCorruptFile) }
                return try DraftFile(local: url)
            }
            return try DraftFile(name: type == UTType.png.identifier ? "Image.png" : "Image.jpg", bytes: data)
        }
    }

    private func drop(_ items: [NSItemProvider]) -> Bool {
        guard !loading, let item = items.first,
              let type = [UTType.fileURL, .png, .jpeg].map({ $0.identifier })
                .first(where: { item.hasItemConformingToTypeIdentifier($0) }) else { return false }
        loading = true
        item.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            Task { @MainActor in
                loading = false
                if active { ingest(data, type) }
            }
        }
        return true
    }

    private func capture() {
        if !CGPreflightScreenCaptureAccess() {
            guard !denied, CGRequestScreenCaptureAccess() else {
                denied = true
                notice = "Enable Desk in System Settings → Privacy & Security → Screen Recording, then reopen Desk."
                return
            }
        }
        prepare {
            try DraftFile.capture { url in
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-i", "-t", "png", url.path]
                try task.run()
                task.waitUntilExit()
                return task.terminationStatus == 0 && FileManager.default.fileExists(atPath: url.path)
            }
        }
    }
}
