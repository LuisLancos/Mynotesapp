import AppKit
import MyNotesCore
import SwiftUI

/// A file shown in the panel: a Markdown preview, the text to edit, or both side by side.
struct FileViewerView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var document: FileDocument
    let actions: AppActions
    let openLink: (URL) -> Void
    let save: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let problem = document.problem {
                VStack(spacing: 12) {
                    Image(systemName: "doc.questionmark")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(problem).foregroundStyle(.secondary)
                    Button("Open with Its Usual App") { NSWorkspace.shared.open(document.url) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
            Divider()
            statusBar
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder private var content: some View {
        if document.isMarkdown {
            switch document.mode {
            case .preview:
                preview
            case .source:
                source
            case .split:
                HSplitView {
                    source.frame(minWidth: 240)
                    preview.frame(minWidth: 240)
                }
            }
        } else {
            source
        }
    }

    private var source: some View {
        CodeEditorView(
            text: $document.text,
            language: document.language,
            isEditable: document.isEditable,
            wrapLines: document.wrapLines
        )
    }

    private var preview: some View {
        MarkdownWebView(
            title: document.url.lastPathComponent,
            html: document.previewBody(),
            baseURL: document.url.deletingLastPathComponent(),
            openLink: openLink
        )
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                state.sidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help(state.sidebarVisible ? "Hide the sidebar" : "Show the sidebar")
            Button {
                state.activeFile = nil
            } label: {
                Label("Notes", systemImage: "chevron.left")
            }
            .help("Back to your notes. The file stays open under External Files.")
            Image(nsImage: NSWorkspace.shared.icon(forFile: document.url.path))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(document.url.lastPathComponent).fontWeight(.semibold)
                    if document.isDirty {
                        Text("— Edited").foregroundStyle(.secondary)
                    }
                }
                Text((document.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer()

            if document.isMarkdown, document.problem == nil {
                Picker("View", selection: $document.mode) {
                    ForEach(ReaderMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if document.problem == nil, !(document.isMarkdown && document.mode == .preview) {
                Toggle("Wrap", isOn: $document.wrapLines)
                    .toggleStyle(.button)
                .help("Wrap long lines")
            }
            if document.isEditable, document.url.pathExtension.lowercased() == "json" {
                Button("Tidy JSON") {
                    if let pretty = TextFormats.prettyJSON(document.text) {
                        document.text = pretty + "\n"
                    } else {
                        actions.inform("This isn’t valid JSON", "Fix the error first, then it can be laid out with indentation.")
                    }
                }
                .help("Lay the JSON out with indentation")
            }
            if document.problem == nil {
                if document.isEditable {
                    Button("Save", action: save)
                        .disabled(!document.isDirty)
                        .help(document.isDirty ? "Save your changes to the file (⌘S)" : "No changes to save")
                } else {
                    Label("Read only", systemImage: "lock")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help("This file is not UTF-8 text, so it is shown without editing to avoid damaging it")
                }
            }
            Button {
                let reference = ReferenceFactory.file(at: document.url)
                actions.newNote(text: document.url.lastPathComponent + "\n\n", references: [reference])
            } label: {
                Image(systemName: "note.text.badge.plus")
            }
            .help("Start a note that points to this file")
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([document.url])
            } label: {
                Image(systemName: "folder")
            }
            .help("Show in Finder")
            Button {
                state.pinned.toggle()
            } label: {
                Image(systemName: state.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(state.pinned ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.borderless)
            .help(state.pinned ? "Pinned: stays open while you use other apps" : "Pin to keep this panel open while you use other apps")
            Button(action: close) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Close this file (⌘W)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .windowDragArea()
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text(document.languageName)
            if document.problem == nil {
                Text("\(document.lineCount) lines")
                Text("\(document.wordCount) words")
                if !document.isEditable {
                    Label("Read-only: not saved as UTF-8 text", systemImage: "lock")
                }
            }
            Spacer()
            Text("⌘F to find")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .windowDragArea()
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
