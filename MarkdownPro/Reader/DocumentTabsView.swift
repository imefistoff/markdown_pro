import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarkdownProCore

/// The detail pane while a document is showing: the tab row above the rendered
/// markdown. Recently shown tabs keep their web view, so switching is instant.
struct DocumentPane: View {
    @ObservedObject var docs: DocumentsModel
    /// Tabs with a web view, most recent first. Each one is a separate web process.
    @State private var loaded: [String] = []
    private static let maxLoaded = 5

    var body: some View {
        let active = docs.tabs.active
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                DocumentTabBar(docs: docs)
                DocumentWidthButton()
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 10)
            }
            .background(.bar)
            Divider()
            ZStack {
                ForEach(docs.tabs.tabs.filter { $0.path == active || loaded.contains($0.path) }) { tab in
                    MarkdownWebView(
                        markdown: docs.texts[tab.path]?.markdown ?? "",
                        baseURL: URL(fileURLWithPath: tab.path).deletingLastPathComponent(),
                        isVisible: tab.path == active,
                        initialScroll: docs.scrollPositions[tab.path] ?? 0,
                        onScroll: { docs.scrollPositions[tab.path] = $0 })
                    .zIndex(tab.path == active ? 1 : 0)
                    .allowsHitTesting(tab.path == active)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(active.map { ($0 as NSString).lastPathComponent } ?? "Documents")
        .navigationSubtitle(active.map { ($0 as NSString).deletingLastPathComponent } ?? "")
        .onChange(of: active, initial: true) { _, path in
            guard let path else { return }
            loaded = Array(([path] + loaded.filter { $0 != path }).prefix(Self.maxLoaded))
        }
    }
}

private struct DocumentTabBar: View {
    @ObservedObject var docs: DocumentsModel
    @State private var drag: Drag?

    private struct Drag {
        let path: String
        let startIndex: Int
        var translation: CGFloat = 0
    }

    var body: some View {
        GeometryReader { geometry in
            let tabs = docs.tabs.tabs
            // Equal widths, so a drag distance maps straight to a position.
            let width = min(max(geometry.size.width / CGFloat(max(tabs.count, 1)), 110), 200)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            DocumentTabItem(docs: docs, tab: tab)
                                .frame(width: width)
                                .offset(x: offset(of: tab.path, at: index, width: width))
                                .zIndex(drag?.path == tab.path ? 1 : 0)
                                .gesture(reorder(tab.path, at: index, width: width))
                        }
                    }
                }
                .onChange(of: docs.tabs.active, initial: true) { _, path in
                    if let path { proxy.scrollTo(path) }
                }
            }
        }
        .frame(height: 32)
    }

    private func offset(of path: String, at index: Int, width: CGFloat) -> CGFloat {
        guard let drag, drag.path == path else { return 0 }
        return drag.translation - CGFloat(index - drag.startIndex) * width
    }

    private func reorder(_ path: String, at index: Int, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                var current = drag ?? Drag(path: path, startIndex: index)
                current.translation = value.translation.width
                drag = current
                let target = current.startIndex + Int((current.translation / width).rounded())
                if target != docs.tabs.tabs.firstIndex(where: { $0.path == path }) {
                    withAnimation(.easeOut(duration: 0.15)) { docs.tabs.move(path, to: target) }
                }
            }
            .onEnded { _ in
                withAnimation(.easeOut(duration: 0.15)) { drag = nil }
            }
    }
}

private struct DocumentTabItem: View {
    @ObservedObject var docs: DocumentsModel
    let tab: DocumentTabs.Tab
    @State private var isHovering = false

    private var name: String { (tab.path as NSString).lastPathComponent }
    private var isActive: Bool { docs.tabs.active == tab.path }

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 5) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let folder = docs.tabs.folderHint(for: tab.path) {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .frame(maxWidth: .infinity)
            Button {
                if tab.isPinned {
                    docs.tabs.setPinned(tab.path, false)
                } else {
                    docs.tabs.close(.tab, around: tab.path)
                }
            } label: {
                Image(systemName: tab.isPinned ? "pin.fill" : "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(tab.isPinned || isActive || isHovering ? 1 : 0)
            .help(tab.isPinned ? "Unpin Tab" : "Close Tab")
            .accessibilityLabel(tab.isPinned ? "Unpin \(name)" : "Close \(name)")
        }
        .font(.callout)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(maxHeight: .infinity)
        .background(isActive ? Color.primary.opacity(0.1) : isHovering ? Color.primary.opacity(0.04) : .clear,
                    ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) {
            if isActive { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .overlay(alignment: .trailing) { Divider().padding(.vertical, 7) }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { docs.tabs.activate(tab.path) }
        .help(tab.path)
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { docs.tabs.activate(tab.path) }
        .accessibilityIdentifier("documentTab-\(name)")
    }

    @ViewBuilder
    private var menu: some View {
        Button("Close") { docs.tabs.close(.tab, around: tab.path) }
        closeButton("Close Other Tabs", .others)
        closeButton("Close All Tabs", .all)
        closeButton("Close Tabs to the Left", .left)
        closeButton("Close Tabs to the Right", .right)
        Divider()
        Button("Reopen Closed Tab") { docs.reopenClosedTab() }
            .disabled(docs.tabs.closed.isEmpty)
        Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") {
            docs.tabs.setPinned(tab.path, !tab.isPinned)
        }
        Divider()
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tab.path, forType: .string)
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tab.path)])
        }
        Menu("Open With") {
            ForEach(MarkdownApps.all, id: \.self) { app in
                Button(FileManager.default.displayName(atPath: app.path)) {
                    NSWorkspace.shared.open([URL(fileURLWithPath: tab.path)], withApplicationAt: app,
                                            configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
    }

    private func closeButton(_ title: String, _ scope: DocumentTabs.CloseScope) -> some View {
        Button(title) { docs.tabs.close(scope, around: tab.path) }
            .disabled(docs.tabs.closable(scope, around: tab.path).isEmpty)
    }
}

/// The other apps on this Mac that open markdown files, looked up once.
private enum MarkdownApps {
    static let all: [URL] = {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: .markdown)
            .filter { app in
                guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
                return id != own && seen.insert(id).inserted
            }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }()
}
