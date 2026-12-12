import AppKit
import SwiftUI

/// The dialog that asks for the notes password: to set it, to unlock, or to change it.
/// What you type is kept as you type it, the dialog shows straight away whether a password and
/// its repeat are the same, and the button only works once they are.
final class PasswordPrompt: ObservableObject {
    let title: String
    let text: String
    let problem: String
    let labels: [String]
    let button: String
    /// The fields that have to hold the same text: a new password and its repeat.
    let matching: [Int]

    @Published var values: [String]
    @Published var visible = false

    private var accepted = false
    private var finished = false

    /// The prompt on screen now, if any, and its window.
    private(set) static weak var current: PasswordPrompt?
    private(set) weak var window: NSWindow?

    init(title: String, text: String, problem: String = "", labels: [String], matching: [Int] = [], button: String) {
        self.title = title
        self.text = text
        self.problem = problem
        self.labels = labels
        self.matching = matching
        self.button = button
        values = Array(repeating: "", count: labels.count)
    }

    /// Whether the password and its repeat differ. Nil while there is nothing to compare yet.
    var matches: Bool? {
        let typed = matching.map { values[$0] }
        guard typed.count > 1, !typed.contains(where: \.isEmpty) else { return nil }
        return Set(typed).count == 1
    }

    var ready: Bool {
        !values.contains(where: \.isEmpty) && (matching.count < 2 || matches == true)
    }

    func finish(accept: Bool) {
        guard !finished, !accept || ready else { return }
        accepted = accept
        finished = true
    }

    /// Shows the dialog and waits for it. Returns what was typed, or nil when cancelled.
    func run() -> [String]? {
        let hosting = NSHostingView(rootView: PasswordPromptView(prompt: self))
        // The dialog has no title bar to keep clear of.
        hosting.safeAreaRegions = []
        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.level = .modalPanel
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)
        window.center()

        Self.current = self
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        let session = NSApp.beginModalSession(for: window)
        window.makeKeyAndOrderFront(nil)
        // The dialog's own loop: it ends as soon as a button or Return has said so.
        while !finished {
            if NSApp.runModalSession(session) != .continue { break }
            RunLoop.current.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.03))
        }
        NSApp.endModalSession(session)
        window.orderOut(nil)
        Self.current = nil
        return accepted ? values : nil
    }
}

private struct PasswordPromptView: View {
    @ObservedObject var prompt: PasswordPrompt
    @FocusState private var focus: Int?
    @State private var lastFocus = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(prompt.title)
                    .font(.headline)
            }
            if !prompt.problem.isEmpty {
                Text(prompt.problem)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(prompt.text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                ForEach(prompt.labels.indices, id: \.self) { index in
                    Group {
                        if prompt.visible {
                            TextField(prompt.labels[index], text: $prompt.values[index])
                        } else {
                            SecureField(prompt.labels[index], text: $prompt.values[index])
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: index)
                    .onSubmit { submit(from: index) }
                }
            }

            Toggle("Show what I type", isOn: $prompt.visible)

            if prompt.matching.count > 1 {
                // Always takes its line, so the dialog does not jump when it appears.
                Label(
                    prompt.matches == false ? "The two passwords are different" : "The two passwords match",
                    systemImage: prompt.matches == false ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
                )
                .font(.callout)
                .foregroundStyle(prompt.matches == false ? Color.orange : Color.green)
                .opacity(prompt.matches == nil ? 0 : 1)
            }

            HStack {
                Spacer()
                Button("Cancel") { prompt.finish(accept: false) }
                    .keyboardShortcut(.cancelAction)
                Button(prompt.button) { prompt.finish(accept: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!prompt.ready)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focus = 0 }
        .onChange(of: focus) { _, new in
            if let new { lastFocus = new }
        }
        .onChange(of: prompt.visible) { _, _ in
            // Showing or hiding the text swaps the fields; the cursor stays where it was.
            let field = lastFocus
            DispatchQueue.main.async { focus = field }
        }
    }

    /// Return goes to the next field that is still empty, and finishes once everything is in order.
    private func submit(from index: Int) {
        if prompt.ready {
            prompt.finish(accept: true)
        } else if let next = prompt.values.indices.first(where: { $0 > index && prompt.values[$0].isEmpty })
                    ?? prompt.values.indices.first(where: { prompt.values[$0].isEmpty }) {
            focus = next
        } else if index + 1 < prompt.values.count {
            focus = index + 1
        }
    }
}
