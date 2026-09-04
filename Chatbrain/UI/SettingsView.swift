import AppKit
import SwiftUI

/// Settings: the API key and the model choice.
struct SettingsView: View {
    let onBack: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(SessionStore.self) private var store

    @State private var keyInput = ""
    @State private var message: String?
    @State private var isError = false

    // Project-folder move form.
    @State private var moveSource: String?
    @State private var moveTarget = ""
    @State private var moveMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    apiKeySection
                    modelSection
                    projectFoldersSection
                    privacySection
                    diagnosticsSection
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: onBack) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Back")
                        .font(.system(size: 11))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Back to the session list")

            Spacer()

            Text("Settings")
                .font(.system(size: 12, weight: .semibold))

            Spacer()
            // Symmetric spacer on the right so the title stays centred.
            Text("Back")
                .font(.system(size: 11))
                .opacity(0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - API key

    private var apiKeySection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle("Anthropic API key")

            Text(settings.hasAPIKey
                 ? "A key is stored. \"Summarize with AI\" is available in the session detail."
                 : "No key stored. Local summaries keep working; an AI summary needs a key.")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                SecureField("sk-ant-…", text: $keyInput)
                    .accessibilityLabel("Anthropic API key")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .onSubmit(saveKey)

                Button("Save", action: saveKey)
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(.small)

            if settings.hasAPIKey {
                Button("Delete stored key", action: deleteKey)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red.opacity(0.85))
            }

            if let message {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isError ? .red : .green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("The key is stored in the Keychain (service: \(KeychainStore.anthropicService)). "
                 + "It is never written to the settings file or to the cache.")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveKey() {
        do {
            try settings.saveAPIKey(keyInput)
            keyInput = ""
            message = "Key saved."
            isError = false
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }

    private func deleteKey() {
        do {
            try settings.deleteAPIKey()
            message = "Key deleted."
            isError = false
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }

    // MARK: - Model

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle("Summary model")

            Picker("", selection: Binding(
                get: { settings.model },
                set: { settings.model = $0 }
            )) {
                ForEach(SummaryModel.allCases) { model in
                    Text("\(model.displayName) — \(model.note)").tag(model)
                }
            }
            .labelsHidden()
            .pickerStyle(.radioGroup)
            .font(.system(size: 11.5))
            // `labelsHidden()` hides it from the eye and from VoiceOver alike.
            .accessibilityLabel("Summary model")
        }
    }

    // MARK: - Privacy

    // MARK: - Diagnostics

    /// What is wrong, what it means, and where the cache lives.
    ///
    /// The consequence line matters more than the cause: "the cache could not be opened" tells a
    /// user nothing, whereas "search no longer covers every prompt" explains the behaviour they
    /// would otherwise blame on the search being bad.
    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle("Diagnostics")

            let warnings = store.healthWarnings
            if warnings.isEmpty {
                Label("No problems found.", systemImage: "checkmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(warning.summary, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.orange)
                        Text(warning.cause)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(warning.consequence)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.bottom, 2)
                }
            }

            HStack(spacing: 6) {
                Text("Cache")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(cacheDirectory.path)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .padding(.top, 2)

            HStack(spacing: 8) {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.selectFile(
                        cacheDirectory.appendingPathComponent("cache.sqlite").path,
                        inFileViewerRootedAtPath: cacheDirectory.path
                    )
                }
                Text("Deleting it is safe — it rebuilds from ~/.claude.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            .controlSize(.small)
        }
    }

    private var cacheDirectory: URL { SessionCache.defaultDirectory() }

    // MARK: - Project folders

    /// Reassign a moved repo's old sessions to its new folder, in bulk. The per-session version
    /// lives in the row's ⋯ menu; this is the "I moved the whole thing" case.
    private var projectFoldersSection: some View {
        let locations = store.projectLocations
        let moved = locations.filter(\.isMoved)
        return VStack(alignment: .leading, spacing: 7) {
            SectionTitle("Project folders")

            Text("Moved a repo? Point its old sessions at the new folder. Only what Chatbrain shows "
                 + "and the folder a resume opens change — nothing is written under ~/.claude.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if locations.isEmpty {
                Text("No projects yet.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            } else {
                Menu {
                    ForEach(locations) { location in
                        Button {
                            moveSource = location.path
                            moveTarget = location.path
                            moveMessage = nil
                        } label: {
                            Text("\(location.label)  (\(location.count))  —  \(location.path)")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder").font(.system(size: 10))
                        Text(sourceLabel(locations)).font(.system(size: 11)).lineLimit(1)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                TextField("New folder path", text: $moveTarget)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .disabled(moveSource == nil)
                    .onSubmit(performMove)

                HStack(spacing: 8) {
                    Button("Move", action: performMove)
                        .disabled(!canMove)
                    if let moveMessage {
                        Text(moveMessage)
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    }
                }
                .controlSize(.small)
            }

            if !moved.isEmpty {
                Divider().padding(.vertical, 2)
                Text("Moved")
                    .font(.system(size: 9.5, weight: .semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                ForEach(moved) { location in
                    HStack(alignment: .top, spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(location.label)  (\(location.movedCount))")
                                .font(.system(size: 11))
                            if let was = location.originalPaths.first {
                                Text("was \(was)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Button("Reset") {
                            _ = store.resetProject(at: location.path)
                            moveMessage = nil
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var canMove: Bool {
        guard let moveSource else { return false }
        let target = moveTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        return !target.isEmpty && target != moveSource
    }

    private func sourceLabel(_ locations: [ProjectLocation]) -> String {
        if let moveSource, let location = locations.first(where: { $0.path == moveSource }) {
            return "\(location.label)  (\(location.count))"
        }
        return "Choose a project…"
    }

    private func performMove() {
        guard let source = moveSource, canMove else { return }
        let moved = store.moveProject(from: source, to: moveTarget.trimmingCharacters(in: .whitespacesAndNewlines))
        moveMessage = moved > 0 ? "Moved \(moved) session\(moved == 1 ? "" : "s")." : "Nothing moved."
        moveSource = nil
        moveTarget = ""
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle("What gets sent")

            VStack(alignment: .leading, spacing: 3) {
                bullet("An AI summary is produced only when you press \"Summarize with AI\", and only for that one session. There is no bulk or automatic summarizing.")
                bullet("Sent: title, project path, git branch, time range, the first 3 and last 2 prompts, the first and last reply text, and Claude Code's own turn recap.")
                bullet("Not sent: tool outputs, file contents, `thinking` blocks, intermediate prompts.")
                bullet("The input is capped at \(SessionDigest.byteLimit / 1024) KB; the result is cached, so a second request is never sent for the same session.")
            }

            Text("Nothing is ever written under ~/.claude; the app only reads.")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .padding(.top, 2)
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Text("•")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }
}
