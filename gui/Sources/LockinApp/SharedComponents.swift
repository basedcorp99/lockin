import SwiftUI
import AppKit
import LockinCore

enum Formatters {
    static let shortTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static let fullDeadline: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static let shortDateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func deadlineString(_ date: Date, relativeTo now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            return shortTime.string(from: date)
        }
        return fullDeadline.string(from: date)
    }
}

struct CardContainer<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(color)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(0.14))
        )
    }
}

/// Reliable macOS selectable chip button with clear visual active state
/// (unlike `.buttonStyle(.bordered)` + `.tint`, which ignores tint on macOS push buttons).
struct SelectableChipButton: View {
    let title: String
    let isSelected: Bool
    var activeColor: Color = .accentColor
    var compact: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, compact ? 9 : 11)
                .padding(.vertical, compact ? 4 : 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(backgroundColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }

    private var backgroundColor: Color {
        if isSelected {
            return activeColor
        }
        return isHovering ? Color.primary.opacity(0.10) : Color.primary.opacity(0.05)
    }

    private var borderColor: Color {
        if isSelected {
            return activeColor
        }
        return Color.primary.opacity(isHovering ? 0.22 : 0.12)
    }
}

/// Plain-text monospaced NSTextView with smart quotes/dashes disabled for editing JSON safely.
struct MonospacedCodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        if textView.string != text {
            let selected = textView.selectedRanges
            textView.string = text
            textView.selectedRanges = selected
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MonospacedCodeEditor
        init(_ parent: MonospacedCodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}

struct BannerStrip: View {
    let banner: StatusBanner
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(banner.message)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(tint.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var tint: Color {
        switch banner.kind {
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        case .info: return .accentColor
        }
    }

    private var icon: String {
        switch banner.kind {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .info: return "info.circle.fill"
        }
    }
}

struct ConfigSyncBar: View {
    @EnvironmentObject private var vm: LockinViewModel
    @Binding var showingRawJSON: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(abbreviatedPath(vm.configURL.path))
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)

                        if vm.configFileMissing {
                            StatusPill(text: "File Missing", color: .orange)
                        } else if vm.autosaveError != nil {
                            StatusPill(text: "Not Saved", color: .red)
                        } else if vm.hasPendingAutosave {
                            StatusPill(text: "Saving…", color: .accentColor)
                        } else if vm.isConfigDirty {
                            StatusPill(text: "Unsaved", color: .accentColor)
                        } else if vm.differsFromDaemonConfig {
                            StatusPill(text: "Not Reloaded", color: .orange)
                        } else if vm.daemonConnected {
                            StatusPill(text: "Synced", color: .green)
                        }
                    }

                    if let saveErr = vm.autosaveError {
                        Text(saveErr)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    } else if let loadErr = vm.configLoadError {
                        Text(loadErr)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    } else if vm.isLockedIn {
                        Text("Active lock-in: changes save automatically; new blocklist hosts apply immediately; removals & mode changes apply to future sessions.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Menu {
                    Button("Choose Config File…") { vm.chooseConfigFile() }
                    Button("Use Default (~/.config/lockin/config.json)") { vm.resetToDefaultConfigURL() }
                        .disabled(vm.configURL == LockinPaths.defaultConfigURL)
                    Divider()
                    Button("Reload from Disk") { vm.loadConfigFromDisk(silent: false) }
                    Button("Revert to Saved") { vm.discardDraftChanges() }
                        .disabled(!vm.isConfigDirty)
                    Divider()
                    Button("View / Edit Raw JSON…") { showingRawJSON = true }
                    Button("Reveal in Finder") { vm.revealConfigInFinder() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)

                if vm.configFileMissing {
                    Button("Init File") {
                        vm.createDefaultConfigFile()
                    }
                }

                if vm.isSavingConfig {
                    ProgressView()
                        .controlSize(.small)
                } else if vm.autosaveError != nil {
                    Button("Retry") {
                        Task { await vm.saveAndReloadConfig() }
                    }
                    .disabled(!vm.draftValidationIssues.isEmpty || !vm.daemonConnected)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))

            if let firstIssue = vm.draftValidationIssues.first {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                    Text(firstIssue)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
            }

            Divider()
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

struct RawJSONSheet: View {
    @EnvironmentObject private var vm: LockinViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @State private var parseError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Configuration JSON")
                        .font(.headline)
                    Text("Edit raw JSON directly. Applying saves the file and reloads the daemon automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            MonospacedCodeEditor(text: $text)
                .frame(minHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                )

            if let parseError {
                Text(parseError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let err = vm.applyRawJSON(text) {
                        parseError = err
                    } else {
                        parseError = nil
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 600, height: 500)
        .onAppear {
            text = vm.draftJSONString()
        }
    }
}
