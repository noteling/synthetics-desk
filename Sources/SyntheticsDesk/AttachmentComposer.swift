import DeskCore
import SwiftUI
import UniformTypeIdentifiers

struct AttachmentComposer: View {
    let desk: DeskSession
    let target: DeskSession.Destination
    let name: String
    let maximum: CGFloat
    @State private var loading = false
    @State private var notice: String?
    @State private var confirmCapture = false
    @State private var denied = false
    @State private var active = true

    private var file: DraftFile? { desk.file(at: target) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if loading { Text("Preparing attachment…").font(DeskStyle.small).padding(.horizontal, 8) }
            if let notice { Text(notice).font(DeskStyle.small).foregroundStyle(DeskStyle.bad).padding(.horizontal, 8) }
            if let file {
                HStack {
                    if ["image/png", "image/jpeg"].contains(file.mime), let image = NSImage(data: file.bytes) {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 80)
                    } else {
                        Image(systemName: "doc")
                    }
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    Text(file.bytes.count.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
                    Button("Remove") { desk.attach(nil, at: target); notice = nil }.disabled(loading)
                }.font(.system(size: 13)).padding(.horizontal, 8)
            }
            Composer(text: Binding(
                get: { desk.draft(at: target) },
                set: { desk.edit($0, at: target) }
            ), maximum: maximum - 60, pasteAttachment: paste, send: send)
            .overlay(alignment: .topLeading) {
                if desk.draft(at: target).isEmpty {
                    // Lines up with the text view's own inset.
                    Text("Message \(name)").font(DeskStyle.text).foregroundStyle(DeskStyle.quiet)
                        .padding(.leading, 9).padding(.top, 8)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .help("Return sends · In a list, Return adds an item and ⌘Return sends · Shift-Return adds a line · ⌘B bold · ⌘I italic")
            HStack(spacing: 4) {
                Group {
                    tool("paperclip", "Attach or replace a file · up to 10 MiB", choose)
                    tool("camera.viewfinder", "Capture a region of the screen") { confirmCapture = true }
                        .alert("Capture a region?", isPresented: $confirmCapture) {
                            Button("Cancel", role: .cancel) {}
                            Button("Capture") { capture() }
                        } message: {
                            Text("Desk needs Screen Recording permission to preview your selection. Nothing uploads until Send.")
                        }
                }.disabled(loading)
                Spacer(minLength: 0)
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold)).frame(width: 18, height: 18)
                }
                .buttonStyle(.borderedProminent)
                .disabled(loading || !desk.canCompose || !ChatSubmission.allowed(desk.draft(at: target), file: file))
                .help("Send").accessibilityLabel("Send")
            }
        }
        .padding(6)
        .background(DeskStyle.box, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(DeskStyle.line) }
        .padding(.horizontal, 16).padding(.bottom, 14).padding(.top, 4)
        .onDrop(of: [.fileURL, .png, .jpeg], isTargeted: nil, perform: drop)
        .onDisappear { active = false }
        .onAppear { active = true }
    }

    private func tool(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(DeskStyle.quiet)
                .frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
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
