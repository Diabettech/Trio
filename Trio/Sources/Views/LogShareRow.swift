import MessageUI
import SwiftUI

struct LogShareRow: View {
    let title: LocalizedStringKey
    var footnote: LocalizedStringKey?
    let kinds: [LogExport.Kind]
    let logExport: LogExport?
    /// Opens Mail to this address with the logs attached; the share sheet is used when Mail is not set up.
    var recipient: String?

    @State private var showKinds = false
    @State private var showDays = false
    @State private var pendingKind: LogExport.Kind?
    @State private var isPreparing = false
    @State private var file: URL?
    @State private var sharedFile: SharedFile?
    @State private var showError = false

    var body: some View {
        VStack(alignment: .leading) {
            Button(action: start) {
                HStack {
                    Text(title)
                        .foregroundColor(.primary)
                    Spacer()
                    if isPreparing {
                        ProgressView()
                    } else {
                        Image(systemName: "chevron.right")
                            .foregroundColor(.secondary)
                            .font(.footnote)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(isPreparing || logExport == nil || kinds.isEmpty)

            if let footnote {
                Text(footnote)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
        .glassActionSheet(
            "Share Logs",
            message: Text("Your Nightscout address, passwords and device serial numbers are removed."),
            isPresented: $showKinds,
            actions: kinds.map { kind in
                GlassSheetAction(kind.label) { pendingKind = kind }
            },
            // A cover presented while another is still dismissing never appears and blocks touches
            onDismiss: {
                if pendingKind != nil { showDays = true }
            }
        )
        .glassActionSheet(
            "How far back?",
            isPresented: $showDays,
            actions: [
                GlassSheetAction("Last 24 Hours") { share(days: 1) },
                GlassSheetAction("Last 3 Days") { share(days: 3) },
                GlassSheetAction("Last 7 Days") { share(days: 7) }
            ],
            onCancel: { pendingKind = nil }
        )
        // item: hands the file to the sheet; isPresented: could build it before file was set and share nothing
        .sheet(item: $sharedFile, onDismiss: discardFile) { shared in
            // The share sheet takes seconds to build on device; keep the spinner until it shows
            Group {
                // An unreadable zip takes the share sheet rather than an email with nothing attached.
                if let recipient, MFMailComposeViewController.canSendMail(), let data = try? Data(contentsOf: shared.url) {
                    LogMailView(recipient: recipient, fileName: shared.url.lastPathComponent, data: data)
                        // A swipe would close Mail without its Cancel and draft prompt.
                        .interactiveDismissDisabled()
                } else {
                    ShareSheet(activityItems: [shared.url])
                }
            }
            .onAppear { isPreparing = false }
        }
        .alert("Could not prepare logs", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        }
    }

    private func start() {
        guard !isPreparing else { return }
        if kinds.count == 1 {
            pendingKind = kinds.first
            showDays = true
        } else {
            pendingKind = nil
            showKinds = true
        }
    }

    private func share(days: Int) {
        guard let kind = pendingKind, let logExport else { return }
        pendingKind = nil
        isPreparing = true
        Task { @MainActor in
            do {
                let url = try await logExport.makeFile(kind, days: days)
                file = url
                sharedFile = SharedFile(url: url)
            } catch {
                isPreparing = false
                warning(.ui, "Preparing logs for sharing failed", error: error)
                showError = true
            }
        }
    }

    private func discardFile() {
        isPreparing = false
        guard let file else { return }
        self.file = nil
        Task.detached(priority: .utility) {
            LogExport.discard(file)
        }
    }
}

private struct LogMailView: UIViewControllerRepresentable {
    let recipient: String
    let fileName: String
    let data: Data
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([recipient])
        mail.setSubject("Trio logs")
        mail.addAttachmentData(data, mimeType: "application/zip", fileName: fileName)
        return mail
    }

    func updateUIViewController(_: MFMailComposeViewController, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }

        func mailComposeController(_: MFMailComposeViewController, didFinishWith _: MFMailComposeResult, error _: Error?) {
            dismiss()
        }
    }
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private extension LogExport.Kind {
    var label: LocalizedStringKey {
        switch self {
        case .all: return "All Logs"
        case .pump: return "Pump Logs"
        case .cgm: return "CGM Logs"
        }
    }
}
