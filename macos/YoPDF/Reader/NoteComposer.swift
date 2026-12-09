import AppKit
import SwiftUI
import YoPDFCore

/// Presents both editors from the reader. An expanded sheet belongs to the
/// reader window, so the compact popover's anchor cannot shift the sheet.
///
/// Both editors read the store's one session, so there is no second copy of the
/// draft to drift away from the first.
struct NoteComposerPresentation: ViewModifier {
    @ObservedObject var store: NoteComposerStore
    let model: PDFDocumentModel
    let fallbackAnchor: CGRect
    let onEditGroupEntry: (NoteSelection, NoteThreadEntry) -> Void

    #if DEBUG
    @State private var autoExpandedSessionID: UUID?
    #endif

    func body(content: Content) -> some View {
        content
            .popover(
                isPresented: popoverPresentation,
                attachmentAnchor: .rect(.rect(store.session?.anchorRect ?? fallbackAnchor)),
                arrowEdge: .top
            ) {
                if let session = store.session {
                    NoteComposerView(
                        session: session,
                        model: model,
                        onDismiss: store.end,
                        onExpand: store.expand,
                        onEditGroupEntry: onEditGroupEntry
                    )
                    .id(session.id)
                    .onAppear {
                        #if DEBUG
                        if UserDefaults.standard.bool(forKey: "YOPDF_SCREENSHOT_EXPANDED"),
                           autoExpandedSessionID != session.id {
                            autoExpandedSessionID = session.id
                            store.expand()
                        }
                        #endif
                    }
                }
            }
            .sheet(isPresented: expandedPresentation) {
                if let session = store.session {
                    NoteStickerSheetEditor(session: session, model: model) {
                        saveExpanded(session)
                    }
                    // Cancel restores the snapshot taken when the sheet opened, so
                    // a different session must not inherit it.
                    .id(session.id)
                }
            }
    }

    private var popoverPresentation: Binding<Bool> {
        Binding(
            get: { store.presentation == .popover },
            set: { presented in
                if !presented { store.popoverDismissed() }
            }
        )
    }

    private var expandedPresentation: Binding<Bool> {
        Binding(
            get: { store.presentation == .expanded },
            set: { presented in
                if !presented { store.collapse() }
            }
        )
    }

    private func saveExpanded(_ session: NoteComposerSession) -> String? {
        switch session.commit(to: model) {
        case .success:
            if session.isGroupComposer {
                session.prepareNextGroupEntry()
            } else {
                store.end()
            }
            return nil
        case let .failure(error):
            return error.errorDescription ?? "The note was not saved."
        }
    }
}

extension NoteComposerSession {
    /// Read on every render so both editors reflect current annotation permissions.
    func editorPermissions(in model: PDFDocumentModel) -> NotePermissions {
        switch mode {
        case .create:
            return model.canCreateNote
                ? NotePermissions(canEditContents: true, canChangeStyle: true, canDelete: true)
                : .none
        case let .edit(note):
            return model.notePermissions(for: note)
        case .group:
            return model.canCreateNote
                ? NotePermissions(canEditContents: true, canChangeStyle: true, canDelete: false)
                : .none
        }
    }
}

/// The note popover.
///
/// Nothing here writes to the PDF until Save. The body and the complete sticker
/// style live in `NoteComposerSession`, not in this view's state, so closing and
/// rebuilding the popover cannot throw the draft away.
struct NoteComposerView: View {

    @ObservedObject var session: NoteComposerSession
    @ObservedObject var model: PDFDocumentModel
    let onDismiss: () -> Void
    let onExpand: () -> Void
    let onEditGroupEntry: (NoteSelection, NoteThreadEntry) -> Void

    /// A failure reported by the last Save. Local on purpose: it describes one
    /// attempt, and the text it failed to save is not local state.
    @State private var errorMessage: String?
    @State private var focusRequest = 0

    private var permissions: NotePermissions {
        session.editorPermissions(in: model)
    }

    /// Whether the note this composer is working on is still there.
    private var status: NoteDraftStatus {
        session.status(in: model)
    }

    private var trimmedText: String {
        session.contents.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        status.isReady && !trimmedText.isEmpty && !permissions.isReadOnly
    }

    private var additionalGroupNotes: [String] {
        guard case let .edit(note) = session.mode, note.groupCount > 1 else { return [] }
        return Array(note.threadContents.dropFirst())
    }

    private var groupSelection: NoteSelection? {
        guard case let .group(note) = session.mode else { return nil }
        return note
    }

    private var groupEntries: [NoteThreadEntry] {
        guard let groupSelection else { return [] }
        return model.noteMarkers.first(where: {
            $0.id == groupSelection.id && $0.pageIndex == groupSelection.pageIndex
        })?.threadEntries ?? groupSelection.threadEntries
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if session.isGroupComposer {
                groupThread
            } else if !additionalGroupNotes.isEmpty {
                legacyGroupNotes
            }

            if !status.isReady {
                detachedNotice
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color(red: 0.62, green: 0.16, blue: 0.12))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if session.isGroupComposer {
                if status.isReady && !permissions.isReadOnly {
                    groupComposerRow
                }
            } else if permissions.isReadOnly {
                readOnlyCard
            } else {
                NoteCompactComposer(
                    text: $session.contents,
                    style: styleBinding,
                    templateSelection: templateSelectionBinding,
                    canEditContents: permissions.canEditContents,
                    canChangeStyle: permissions.canChangeStyle,
                    canSubmit: canSave,
                    showsCancel: session.isEditing,
                    submitSymbol: session.isEditing ? "checkmark" : "arrow.up",
                    submitTitle: session.isEditing ? "Save" : "Add",
                    focusRequest: focusRequest,
                    onCancel: session.isEditing ? onDismiss : nil,
                    onExpand: onExpand,
                    onDelete: deleteAction,
                    onSubmit: { save() }
                )
            }
        }
        .padding(14)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("pdf-thought-capture-popover")
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(headerTitle)
                .font(.callout)
                .lineLimit(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(session.pageLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()

            if permissions.isContentsLocked {
                Image(systemName: "lock.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("This note’s text is locked. Its sticker and colour can still be changed.")
            }

            if (!session.isEditing && !session.isGroupComposer) || permissions.isReadOnly {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(.borderless)
                .help(permissions.isReadOnly ? "Close this note" : "Cancel")
                .accessibilityLabel(permissions.isReadOnly ? "Close" : "Cancel")
            }
        }
    }

    private var headerTitle: String {
        if let excerpt = session.excerpt, !excerpt.isEmpty { return excerpt }
        if !session.style.displayTitle.isEmpty { return session.style.displayTitle }
        return "Page note"
    }

    private var legacyGroupNotes: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Other notes in this group (\(additionalGroupNotes.count))")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(additionalGroupNotes.indices, id: \.self) { index in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(index + 2)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 18, alignment: .trailing)
                            Text(additionalGroupNotes[index].isEmpty
                                ? "Empty note"
                                : additionalGroupNotes[index])
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.top, 5)
            }
            .frame(maxHeight: 220)
        }
    }

    /// One sticker paper card per saved note, then an empty composer for the
    /// next entry in the thread.
    private var groupThread: some View {
        VStack(spacing: 11) {
            Divider()

            ScrollView(.vertical) {
                VStack(spacing: 9) {
                    ForEach(groupEntries.indices, id: \.self) { index in
                        groupEntryRow(groupEntries[index])
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(maxHeight: 320)

            Divider()
        }
    }

    private func groupEntryRow(_ entry: NoteThreadEntry) -> some View {
        let selection = groupSelection.flatMap {
            model.noteSelection(forThreadEntry: entry, in: $0)
        }
        let rowPermissions = selection.map { model.notePermissions(for: $0) } ?? .none

        return HStack(alignment: .top, spacing: 11) {
            NoteStickerArtwork(motif: entry.style.motif)
                .frame(width: 31, height: 31)

            Text(entry.contents.isEmpty ? "Empty note" : entry.contents)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                Button("Edit Note", systemImage: "pencil") {
                    guard let groupSelection else { return }
                    onEditGroupEntry(groupSelection, entry)
                }
                .disabled(!rowPermissions.canEditContents && !rowPermissions.canChangeStyle)

                Button("Copy Text", systemImage: "doc.on.doc") {
                    copy(entry.contents)
                }

                Divider()

                Button("Delete Note", systemImage: "trash", role: .destructive) {
                    guard let selection, model.deleteNote(selection) else {
                        errorMessage = NoteEditError.permissionDenied.errorDescription
                        return
                    }
                    onDismiss()
                }
                .disabled(!rowPermissions.canDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 20, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Note actions")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .noteStickerPaper(entry.style, compact: true)
    }

    private var groupComposerRow: some View {
        NoteCompactComposer(
            text: $session.contents,
            style: styleBinding,
            templateSelection: templateSelectionBinding,
            canEditContents: permissions.canEditContents,
            canChangeStyle: permissions.canChangeStyle,
            canSubmit: canSave,
            showsCancel: false,
            submitSymbol: "arrow.up",
            submitTitle: "Add",
            focusRequest: focusRequest,
            onExpand: onExpand,
            onSubmit: { save() }
        )
    }

    /// A read-only note is still readable in the same paper treatment. There is
    /// no disabled submit button pretending that a write is possible.
    private var readOnlyCard: some View {
        HStack(alignment: .top, spacing: 9) {
            NoteStickerArtwork(motif: session.style.motif)
                .frame(width: 29, height: 29)
            Text(session.contents)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .noteStickerPaper(session.style, compact: true)
    }

    /// Shown when the note has gone away — deleted, undone, or left behind by a
    /// document that was replaced.
    ///
    /// The text is deliberately still here. Nothing is redirected to another
    /// note, because there is no way to know which note the user meant.
    private var detachedNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(detachedMessage)
                .font(.caption)
                .foregroundStyle(Color(red: 0.62, green: 0.16, blue: 0.12))
                .fixedSize(horizontal: false, vertical: true)
            if !trimmedText.isEmpty {
                Button("Copy Text") {
                    copyContents()
                }
                .buttonStyle(.link)
                .font(.caption)
                .help("Copy the note’s text so it is not lost")
            }
        }
    }

    private var detachedMessage: String {
        switch status {
        case .ready:
            return ""
        case .documentReplaced:
            return "This note was started in a document that is no longer open. Your text is still here — copy it, or cancel."
        case .noteRemoved:
            return "This note is no longer in the document. Your text is still here — copy it, or cancel."
        case .commentingDisabled:
            return "This document no longer accepts notes. Your text is still here — copy it, or cancel."
        }
    }

    // MARK: - Bindings

    private var styleBinding: Binding<NoteStickerStyle> {
        Binding(
            get: { session.style },
            set: { session.style = $0 }
        )
    }

    private var templateSelectionBinding: Binding<NoteTemplateSelection> {
        Binding(
            get: { session.templateSelection },
            set: { session.templateSelection = $0 }
        )
    }

    // MARK: - Actions

    private func save() {
        errorMessage = nil
        switch session.commit(to: model) {
        case .success:
            if session.isGroupComposer {
                session.prepareNextGroupEntry()
                focusRequest += 1
            } else {
                onDismiss()
            }
        case let .failure(error):
            errorMessage = error.errorDescription
        }
    }

    private var deleteAction: (() -> Void)? {
        guard case let .edit(note) = session.mode,
              permissions.canDelete,
              status.isReady
        else { return nil }
        return {
            if model.deleteNote(note) {
                onDismiss()
            } else {
                errorMessage = NoteEditError.permissionDenied.errorDescription
            }
        }
    }

    private func copyContents() {
        copy(session.contents)
    }

    private func copy(_ contents: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(contents, forType: .string)
    }
}
