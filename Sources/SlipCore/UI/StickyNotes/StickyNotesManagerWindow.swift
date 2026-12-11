import AppKit
import SwiftUI

public final class StickyNotesManagerWindowController: NSObject, NSWindowDelegate {
    private let manager: StickyNoteManager
    private var window: NSWindow?

    public init(manager: StickyNoteManager) {
        self.manager = manager
        super.init()
    }

    public func show() {
        if window == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 440),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = L10n.t("notes.manager_title")
            win.titleVisibility = .hidden
            LiquidGlassWindowStyler.configure(win, cornerRadius: 18)
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.contentView = NSHostingView(rootView: StickyNotesManagerView(manager: manager))
            win.center()
            self.window = win
        }
        window?.title = L10n.t("notes.manager_title")
        manager.reloadNotes()
        LiquidGlassWindowStyler.bringToFront(window, isStandardWindow: true)
    }

    public func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow {
            LiquidGlassWindowStyler.handleStandardWindowClosed(win)
        }
        // Keep open desktop sticky notes visible when returning from .regular -> .accessory activation policy
        DispatchQueue.main.async { [weak self] in
            self?.manager.onWindowSyncNeeded?()
        }
    }
}

private struct StickyNotesManagerView: View {
    @ObservedObject var manager: StickyNoteManager
    @ObservedObject private var l10n = L10n.shared
    @State private var query: String = ""
    @State private var notePendingDelete: StickyNote?

    private var filteredNotes: [StickyNote] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return manager.notes }
        return manager.notes.filter {
            $0.derivedTitle.lowercased().contains(trimmed) ||
            $0.markdownContent.lowercased().contains(trimmed)
        }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackdrop(material: .hudWindow, cornerRadius: 18, showBorder: true)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(l10n.string(for: "notes.manager_title"))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    LiquidGlassPillButton(
                        title: manager.areAllNotesHidden ? l10n.string(for: "notes.show_all") : l10n.string(for: "notes.hide_all"),
                        systemImage: manager.areAllNotesHidden ? "eye" : "eye.slash"
                    ) {
                        manager.toggleHideAllNotes()
                    }
                    LiquidGlassPillButton(
                        title: l10n.string(for: "notes.new_note"),
                        systemImage: "plus",
                        accent: .accentColor,
                        isActive: true
                    ) {
                        _ = manager.createNote()
                    }
                }
                .padding(.top, 28)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.system(size: 12))
                    TextField(l10n.string(for: "notes.search"), text: $query)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.08))
                .clipShape(Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                Divider().opacity(0.25)

                if filteredNotes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "note.text")
                            .font(.system(size: 28, weight: .light))
                            .foregroundColor(.secondary.opacity(0.6))
                        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? l10n.string(for: "notes.empty")
                             : l10n.string(for: "panel.no_match"))
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(filteredNotes) { note in
                                LiquidGlassSection {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(note.themeColor.swatchColor)
                                            .frame(width: 10, height: 10)

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(note.derivedTitle)
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                                if note.isArchived {
                                                    Text(l10n.string(for: "notes.archived"))
                                                        .font(.caption2)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 1)
                                                        .background(Color.secondary.opacity(0.2))
                                                        .clipShape(Capsule())
                                                }
                                            }
                                            Text(note.markdownContent.replacingOccurrences(of: "\n", with: " "))
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        if note.isArchived {
                                            LiquidGlassPillButton(title: l10n.string(for: "notes.restore")) {
                                                manager.restoreNote(id: note.id)
                                            }
                                        } else {
                                            LiquidGlassPillButton(title: l10n.string(for: "notes.archive")) {
                                                manager.archiveNote(id: note.id)
                                            }
                                        }

                                        LiquidGlassIconButton(
                                            systemImage: "trash",
                                            isActive: false,
                                            helpText: l10n.string(for: "notes.delete")
                                        ) {
                                            notePendingDelete = note
                                        }
                                    }
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
        }
        .frame(minWidth: 460, minHeight: 380)
        .alert(
            l10n.string(for: "notes.delete_confirm_title"),
            isPresented: Binding(
                get: { notePendingDelete != nil },
                set: { if !$0 { notePendingDelete = nil } }
            )
        ) {
            Button(l10n.string(for: "action.cancel"), role: .cancel) {
                notePendingDelete = nil
            }
            Button(l10n.string(for: "notes.delete"), role: .destructive) {
                if let target = notePendingDelete {
                    manager.deleteNote(id: target.id)
                }
                notePendingDelete = nil
            }
        } message: {
            Text(l10n.string(for: "notes.delete_confirm_msg"))
        }
    }
}
