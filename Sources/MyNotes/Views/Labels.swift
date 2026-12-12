import AppKit
import MyNotesCore
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

extension NoteColor {
    var nsColor: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .gray: return .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    private static var dots: [NoteColor: NSImage] = [:]

    /// A filled circle that keeps its colour inside menus, where symbols are otherwise drawn in one tint.
    var dot: NSImage {
        if let cached = Self.dots[self] { return cached }
        let fill = nsColor
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        Self.dots[self] = image
        return image
    }
}

/// A checklist of every topic and group, for filing notes under as many as you like.
/// It stays open while you tick, and new topics can be made right here.
struct TopicPicker: View {
    let ids: Set<UUID>
    @ObservedObject var store: NotesStore
    let actions: AppActions
    @State private var newName = ""
    @State private var makesGroup = false

    var body: some View {
        let notes = store.notes(withIDs: ids)
        let groups = store.sortedGroups
        let loose = store.topics(inGroup: nil)

        VStack(alignment: .leading, spacing: 8) {
            Text("Topics and Groups").font(.headline)
            if groups.isEmpty && loose.isEmpty {
                Text("There are no topics yet. Type a name below to make the first one.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(groups) { group in
                            Toggle(isOn: groupBinding(group, notes)) {
                                Label(group.name, systemImage: "tray.2").fontWeight(.medium)
                            }
                            .help("Put the note in “\(group.name)” itself")
                            ForEach(store.topics(inGroup: group.id)) { topic in
                                topicRow(topic, notes).padding(.leading, 20)
                            }
                        }
                        if !groups.isEmpty && !loose.isEmpty { Divider().padding(.vertical, 2) }
                        ForEach(loose) { topic in topicRow(topic, notes) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }
            Divider()
            HStack(spacing: 6) {
                TextField(makesGroup ? "New group" : "New topic", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
                Picker("", selection: $makesGroup) {
                    Text("Topic").tag(false)
                    Text("Group").tag(true)
                }
                .labelsHidden()
                .frame(width: 84)
                .help("Make a new topic or a new group. Each stands on its own.")
                Button("Add", action: create)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .toggleStyle(.checkbox)
        .padding(12)
        .frame(width: 300)
    }

    private func topicRow(_ topic: Topic, _ notes: [Note]) -> some View {
        Toggle(isOn: Binding(
            get: { !notes.isEmpty && notes.allSatisfy { $0.topicIDs.contains(topic.id) } },
            set: { on in
                if on { store.assignTopic(topic.id, to: ids) } else { store.unassignTopic(topic.id, from: ids) }
            }
        )) {
            HStack(spacing: 5) {
                if let color = topic.color {
                    Circle().fill(color.color).frame(width: 8, height: 8)
                }
                Text(topic.name)
            }
        }
    }

    private func groupBinding(_ group: TopicGroup, _ notes: [Note]) -> Binding<Bool> {
        Binding(
            get: { !notes.isEmpty && notes.allSatisfy { $0.groupIDs.contains(group.id) } },
            set: { on in
                if on { store.assignGroup(group.id, to: ids) } else { store.unassignGroup(group.id, from: ids) }
            }
        )
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if makesGroup {
            let existing = store.library.groups.first { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            store.assignGroup(existing?.id ?? store.addGroup(name: name), to: ids)
        } else {
            store.assignTopic(actions.topicID(named: name), to: ids)
        }
        newName = ""
    }
}

/// A small picture of a file: the image itself, a frame of a video, the first page of a PDF.
struct FileThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    /// Kinds of file worth showing as a picture rather than an icon.
    static func isVisual(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .pdf)
    }

    /// Pictures are shown as themselves, at a size you can change.
    static func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .image) ?? false
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .quaternaryLabelColor))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: 240, height: 180),
                scale: NSScreen.main?.backingScaleFactor ?? 2,
                representationTypes: .thumbnail
            )
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }
}

/// A divider between two panes that can be dragged to resize them.
struct PaneDivider: View {
    @Binding var size: CGFloat
    let range: ClosedRange<CGFloat>
    var vertical = true
    /// Dragging towards the trailing or bottom edge grows the pane when true, shrinks it when false.
    var grows = true
    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .overlay(
                Rectangle()
                    .fill(hovering || start != nil ? Color.accentColor.opacity(0.35) : Color.clear)
                    .frame(width: vertical ? 7 : nil, height: vertical ? nil : 7)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let from = start ?? size
                                start = from
                                let moved = vertical ? value.translation.width : value.translation.height
                                size = min(max(from + (grows ? moved : -moved), range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in start = nil }
                    )
            )
            .zIndex(1)
            .help("Drag to resize")
    }
}
