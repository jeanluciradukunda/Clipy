//
//  SnippetPickerPanel.swift
//
//  Clipy
//
//  Modern snippet picker panel — Spotlight-style UI for browsing and pasting snippets.
//  Folders are collapsed by default; navigate with arrow keys, expand to see snippets.
//

import SwiftUI
import RealmSwift
import LocalAuthentication
import TipKit

// MARK: - Data Models

struct PickerFolder: Identifiable {
    let id: String
    let title: String
    let isVault: Bool
    let snippets: [PickerSnippet]
}

struct PickerSnippet: Identifiable, Hashable {
    let id: String
    let title: String
    let content: String
    let folderTitle: String
    let hasVariables: Bool
    let isScript: Bool
    let scriptShell: String
    let scriptTimeout: Int
    let isEphemeral: Bool

    init(id: String, title: String, content: String, folderTitle: String, snippetType: Int = CPYSnippet.SnippetType.plainText.rawValue, scriptShell: String = CPYSnippet.defaultShell, scriptTimeout: Int = CPYSnippet.defaultTimeout, isEphemeral: Bool = true) {
        self.id = id
        self.title = title
        self.content = content
        self.folderTitle = folderTitle
        self.isScript = snippetType == CPYSnippet.SnippetType.script.rawValue
        self.scriptShell = scriptShell
        self.scriptTimeout = scriptTimeout
        self.isEphemeral = isEphemeral
        self.hasVariables = !self.isScript && content.contains("%") && SnippetVariableProcessor.availableVariables.contains { content.contains($0.name) }
    }

    var preview: String {
        let line = content.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(2)
            .joined(separator: " \u{2022} ")
        return String(line.prefix(120))
    }
}

// MARK: - ViewModel

@MainActor
class SnippetPickerViewModel: ObservableObject {
    @Published var searchText = ""
    @Published var folders = [PickerFolder]()
    @Published var expandedFolderIDs = Set<String>()

    private let vaultLockObserver = NotificationObserver(name: VaultAuthService.didLock)

    init() {
        digitCapture.onResolve = { [weak self] position in
            // Resolution can land after the picker was dismissed mid-gesture.
            guard SnippetPickerWindowController.shared.window?.isVisible == true else { return }
            self?.pasteQuickIndex(position - 1)
        }
        vaultLockObserver.handler = { [weak self] in
            guard let self else { return }
            let lockedVaults = self.allFolders.filter { $0.isVault && !VaultAuthService.shared.isUnlocked($0.id) }
            self.expandedFolderIDs.subtract(lockedVaults.map(\.id))
            if lockedVaults.contains(where: { $0.snippets.contains { $0.id == self.selectedID } }) {
                self.selectedID = ""
            }
            let selected = self.selectedID
            self.applyFilter()
            if self.visibleIDs.contains(selected) {
                self.selectedID = selected
            }
        }
    }
    @Published var selectedID: String = ""

    private var allFolders = [PickerFolder]()

    // Quick select by position — same two modes as the clip search panel.
    let digitCapture = QuickPasteDigitBuffer()
    static let legacyDigitDebounce: TimeInterval = 0.1

    func handleDigitPress(_ digit: Character, requiresCommand: Bool) {
        digitCapture.press(digit, mode: requiresCommand ? .commandHold : .legacyDebounce(Self.legacyDigitDebounce))
    }

    // Flat list of visible row IDs for keyboard navigation
    var visibleIDs: [String] {
        var ids = [String]()
        for folder in folders {
            ids.append(folder.id)
            if expandedFolderIDs.contains(folder.id) {
                for snippet in folder.snippets {
                    ids.append(snippet.id)
                }
            }
        }
        return ids
    }

    func load(filterFolderID: String? = nil) {
        guard let realm = Realm.safeInstance() else { return }
        let results = realm.objects(CPYFolder.self)
            .sorted(byKeyPath: #keyPath(CPYFolder.index), ascending: true)

        allFolders = results.compactMap { folder -> PickerFolder? in
            guard folder.enable else { return nil }
            if let filterID = filterFolderID, folder.identifier != filterID { return nil }

            let snippets = folder.snippets
                .sorted(byKeyPath: #keyPath(CPYSnippet.index), ascending: true)
                .filter { $0.enable }
                .map { snippet in
                    PickerSnippet(
                        id: snippet.identifier,
                        title: snippet.title,
                        content: snippet.content,
                        folderTitle: folder.title,
                        snippetType: snippet.snippetType,
                        scriptShell: snippet.scriptShell,
                        scriptTimeout: snippet.scriptTimeout,
                        isEphemeral: snippet.isEphemeral
                    )
                }
            guard !snippets.isEmpty else { return nil }
            return PickerFolder(id: folder.identifier, title: folder.title, isVault: folder.isVault, snippets: Array(snippets))
        }

        // If opened for a specific folder, auto-expand it
        if let filterID = filterFolderID,
           let folder = allFolders.first(where: { $0.id == filterID }),
           !folder.isVault || VaultAuthService.shared.isUnlocked(filterID) {
            expandedFolderIDs = [filterID]
        }

        applyFilter()
    }

    func applyFilter() {
        if searchText.isEmpty {
            folders = allFolders
        } else {
            let terms = searchText.lowercased().split(separator: " ").map(String.init)
            folders = allFolders.compactMap { folder in
                // Don't search inside locked vault folders
                if folder.isVault && !VaultAuthService.shared.isUnlocked(folder.id) { return nil }
                let matching = folder.snippets.filter { snippet in
                    let haystack = (snippet.title + " " + snippet.content + " " + snippet.folderTitle).lowercased()
                    return terms.allSatisfy { haystack.contains($0) }
                }
                guard !matching.isEmpty else { return nil }
                return PickerFolder(id: folder.id, title: folder.title, isVault: folder.isVault, snippets: matching)
            }
            // When searching, auto-expand all folders so results are visible
            expandedFolderIDs = Set(folders.map { $0.id })
        }

        // Select first visible item
        if let first = visibleIDs.first {
            selectedID = first
        }
    }

    func moveSelection(by offset: Int) {
        let ids = visibleIDs
        guard !ids.isEmpty else { return }
        guard let currentPos = ids.firstIndex(of: selectedID) else {
            selectedID = ids.first ?? ""
            return
        }
        let newPos = max(0, min(ids.count - 1, currentPos + offset))
        selectedID = ids[newPos]
    }

    func toggleExpand(_ folderID: String) {
        if expandedFolderIDs.contains(folderID) {
            expandedFolderIDs.remove(folderID)
            // Lock vault folders when collapsed
            if let folder = folders.first(where: { $0.id == folderID }), folder.isVault {
                VaultAuthService.shared.lock(folderID)
            }
        } else {
            expandedFolderIDs.insert(folderID)
        }
    }

    private func expandVaultFolder(_ folder: PickerFolder, thenSelectFirst: Bool = false) {
        VaultAuthService.shared.authenticate(folderID: folder.id, reason: "Unlock \"\(folder.title)\" vault") { [weak self] success in
            DispatchQueue.main.async {
                if success, let self, VaultAuthService.shared.isUnlocked(folder.id) {
                    self.expandedFolderIDs.insert(folder.id)
                    if thenSelectFirst, let first = folder.snippets.first {
                        self.selectedID = first.id
                    }
                }
                // Force app activation then panel focus after Touch ID
                NSApp.activate(ignoringOtherApps: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    SnippetPickerWindowController.shared.window?.orderFrontRegardless()
                    SnippetPickerWindowController.shared.window?.makeKey()
                }
            }
        }
    }

    func handleReturn() {
        // If a folder is selected, toggle it
        if let folder = folders.first(where: { $0.id == selectedID }) {
            // Vault folder needs auth to expand
            if folder.isVault && !expandedFolderIDs.contains(selectedID) {
                expandVaultFolder(folder, thenSelectFirst: true)
                return
            }
            toggleExpand(selectedID)
            // Move selection to first snippet if expanding
            if expandedFolderIDs.contains(selectedID),
               let first = folder.snippets.first {
                selectedID = first.id
            }
            return
        }
        // If a snippet is selected, paste it
        pasteSnippet(withID: selectedID)
    }

    func handleRightArrow() {
        // If on a folder, expand it
        if let folder = folders.first(where: { $0.id == selectedID }) {
            if !expandedFolderIDs.contains(selectedID) {
                // Vault folder needs auth
                if folder.isVault {
                    expandVaultFolder(folder, thenSelectFirst: true)
                    return
                }
                expandedFolderIDs.insert(selectedID)
            }
            // Move into the folder
            if let first = folder.snippets.first {
                selectedID = first.id
            }
        }
    }

    func handleLeftArrow() {
        // If on a snippet, collapse its parent and select the folder
        for folder in folders {
            if folder.snippets.contains(where: { $0.id == selectedID }) {
                toggleExpand(folder.id) // This also locks vault folders
                selectedID = folder.id
                return
            }
        }
        // If on an expanded folder, collapse it
        if expandedFolderIDs.contains(selectedID) {
            toggleExpand(selectedID)
        }
    }

    func pasteSnippet(withID id: String) {
        for folder in allFolders {
            if let snippet = folder.snippets.first(where: { $0.id == id }) {
                guard !folder.isVault || VaultAuthService.shared.isUnlocked(folder.id) else {
                    NSSound.beep()
                    return
                }
                UsageMetricsService.shared.track(.snippetPasted)

                if snippet.isScript {
                    // Dismiss picker first, then run script async and paste output
                    let ephemeral = snippet.isEphemeral
                    let concealed = folder.isVault
                    let vaultFolderID = folder.isVault ? folder.id : nil
                    let generation = VaultAuthService.shared.lockGeneration
                    SnippetPickerWindowController.shared.dismiss(relocking: vaultFolderID == nil)
                    ScriptExecutionService.execute(
                        script: snippet.content,
                        shell: snippet.scriptShell,
                        timeout: TimeInterval(snippet.scriptTimeout)
                    ) { result in
                        defer { if vaultFolderID != nil { VaultAuthService.shared.lockAll() } }
                        if let vaultFolderID, !VaultAuthService.shared.isStillUnlocked(vaultFolderID, since: generation) {
                            return
                        }
                        if result.timedOut {
                            Self.showScriptError("Script timed out after \(snippet.scriptTimeout)s")
                        } else if result.exitCode != 0 {
                            let detail = result.error ?? "No error output"
                            Self.showScriptError("Script failed (exit \(result.exitCode)): \(detail)")
                        } else if ephemeral {
                            AppEnvironment.current.pasteService.pasteEphemeral(with: result.output, concealed: concealed)
                        } else {
                            AppEnvironment.current.pasteService.copyToPasteboard(with: result.output, concealed: concealed)
                            AppEnvironment.current.pasteService.paste()
                        }
                    }
                } else {
                    let processed = SnippetVariableProcessor.process(snippet.content)
                    AppEnvironment.current.pasteService.copyToPasteboard(with: processed, concealed: folder.isVault)
                    SnippetPickerWindowController.shared.dismissAndPaste()
                }
                return
            }
        }
    }

    private static func showScriptError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Script Snippet Error"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func pasteQuickIndex(_ index: Int) {
        // Quick-paste only counts visible snippets (not folders)
        let snippetIDs = visibleIDs.filter { id in
            folders.contains { $0.snippets.contains { $0.id == id } }
        }
        guard snippetIDs.indices.contains(index) else { return }
        selectedID = snippetIDs[index]
        pasteSnippet(withID: snippetIDs[index])
    }

    var totalSnippetCount: Int {
        folders.reduce(0) { $0 + $1.snippets.count }
    }

    func reset(filterFolderID: String? = nil) {
        searchText = ""
        expandedFolderIDs = []
        selectedID = ""
        VaultAuthService.shared.lockAll()
        load(filterFolderID: filterFolderID)
    }
}

// MARK: - Panel View

struct SnippetPickerPanelView: View {
    @StateObject private var viewModel = SnippetPickerViewModel()
    @AppStorage(Constants.UserDefaults.snippetPickerQuickPasteRequiresCommand)
    private var quickPasteRequiresCommand = false
    @FocusState private var isSearchFocused: Bool
    let filterFolderID: String?
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.4)
            snippetList
            Divider().opacity(0.4)
            footerBar
        }
        .frame(width: 440, height: 460)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        )
        .overlay(DevBadgeOverlay())
        .onAppear {
            viewModel.reset(filterFolderID: filterFolderID)
            viewModel.digitCapture.onCancel = onDismiss
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isSearchFocused = true
            }
        }
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in viewModel.moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in viewModel.moveSelection(by: 1); return .handled }
        .onKeyPress(.rightArrow, phases: .down) { _ in viewModel.handleRightArrow(); return .handled }
        .onKeyPress(.leftArrow, phases: .down) { _ in viewModel.handleLeftArrow(); return .handled }
        .onKeyPress(.escape) {
            viewModel.digitCapture.reset()
            onDismiss()
            return .handled
        }
        .onKeyPress(.return) { viewModel.handleReturn(); return .handled }
        // Honours the same quickPasteRequiresCommand opt-in as the clip search panel
        .onKeyPress(characters: .init(charactersIn: "1234567890"), phases: .down) { press in
            let expected: EventModifiers = quickPasteRequiresCommand ? .command : []
            if press.modifiers == expected, let digit = press.characters.first {
                viewModel.handleDigitPress(digit, requiresCommand: quickPasteRequiresCommand)
                return .handled
            }
            return .ignored
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "text.snippet")
                .font(.system(size: 18, weight: .light))
                .foregroundStyle(.secondary)

            TextField("Search snippets\u{2026}", text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .light))
                .focused($isSearchFocused)
                .onChange(of: viewModel.searchText) { _, _ in
                    viewModel.applyFilter()
                }

            if !viewModel.searchText.isEmpty {
                Button { viewModel.searchText = ""; viewModel.applyFilter() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - List

    private var snippetList: some View {
        Group {
            if viewModel.folders.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: viewModel.searchText.isEmpty ? "text.snippet" : "magnifyingglass")
                        .font(.system(size: 28, weight: .ultraLight))
                        .foregroundStyle(.quaternary)
                    Text(viewModel.searchText.isEmpty ? "No snippets" : "No matches")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            let rankMap = snippetRankMap()
                            ForEach(viewModel.folders) { folder in
                                folderRow(folder)
                                    .id(folder.id)

                                if viewModel.expandedFolderIDs.contains(folder.id)
                                    && (!folder.isVault || VaultAuthService.shared.isUnlocked(folder.id)) {
                                    ForEach(folder.snippets) { snippet in
                                        snippetRow(snippet, rank: rankMap[snippet.id] ?? 0)
                                            .id(snippet.id)
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: viewModel.selectedID) { _, newValue in
                        withAnimation(.easeOut(duration: 0.08)) {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Folder Row

    private func folderRow(_ folder: PickerFolder) -> some View {
        let isSelected = viewModel.selectedID == folder.id
        let isExpanded = viewModel.expandedFolderIDs.contains(folder.id)

        return HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(.tertiary))
                .rotationEffect(isExpanded ? .degrees(90) : .zero)
                .animation(.easeOut(duration: 0.15), value: isExpanded)
                .frame(width: 14)

            Image(systemName: folder.isVault ? (isExpanded ? "lock.open.fill" : "lock.fill") : "folder.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? .white : folder.isVault ? (isExpanded ? SwiftUI.Color.green : SwiftUI.Color.orange) : SwiftUI.Color.accentColor)
                .frame(width: 26, height: 26)
                .background(
                    isSelected
                        ? AnyShapeStyle(.white.opacity(0.15))
                        : AnyShapeStyle(folder.isVault ? (isExpanded ? SwiftUI.Color.green.opacity(0.1) : SwiftUI.Color.orange.opacity(0.1)) : SwiftUI.Color.accentColor.opacity(0.1))
                )
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            Text(folder.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? .white : .primary)
                .lineLimit(1)

            Spacer()

            Text("\(folder.snippets.count)")
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(.tertiary))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isSelected ? AnyShapeStyle(.white.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.4)))
                .clipShape(Capsule())

            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.4)) : AnyShapeStyle(.quaternary))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isSelected
                ? AnyShapeStyle(SwiftUI.Color.accentColor.opacity(0.85))
                : AnyShapeStyle(SwiftUI.Color.clear)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedID = folder.id
            if folder.isVault && !viewModel.expandedFolderIDs.contains(folder.id) {
                VaultAuthService.shared.authenticate(folderID: folder.id, reason: "Unlock \"\(folder.title)\" vault") { success in
                    DispatchQueue.main.async {
                        if success && VaultAuthService.shared.isUnlocked(folder.id) {
                            viewModel.expandedFolderIDs.insert(folder.id)
                        }
                        NSApp.activate(ignoringOtherApps: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            SnippetPickerWindowController.shared.window?.orderFrontRegardless()
                            SnippetPickerWindowController.shared.window?.makeKey()
                        }
                    }
                }
            } else {
                viewModel.toggleExpand(folder.id)
            }
        }
    }

    private func snippetRankMap() -> [String: Int] {
        var map = [String: Int]()
        var rank = 1
        for folder in viewModel.folders {
            if viewModel.expandedFolderIDs.contains(folder.id) {
                for snippet in folder.snippets {
                    map[snippet.id] = rank
                    rank += 1
                }
            }
        }
        return map
    }

    // MARK: - Snippet Row

    private func snippetRow(_ snippet: PickerSnippet, rank: Int) -> some View {
        let isSelected = viewModel.selectedID == snippet.id

        return HStack(spacing: 8) {
            // Rank number
            Text("\(rank)")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(isSelected ? .white.opacity(0.7) : .secondary.opacity(0.5))
                .frame(width: 18)

            Image(systemName: snippet.isScript ? "terminal.fill" : snippet.hasVariables ? "function" : "doc.text.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : snippet.isScript ? AnyShapeStyle(.green) : snippet.hasVariables ? AnyShapeStyle(.orange) : AnyShapeStyle(.blue))
                .frame(width: 22, height: 22)
                .background(
                    isSelected
                        ? AnyShapeStyle(.white.opacity(0.15))
                        : AnyShapeStyle(snippet.isScript ? SwiftUI.Color.green.opacity(0.08) : snippet.hasVariables ? SwiftUI.Color.orange.opacity(0.08) : SwiftUI.Color.blue.opacity(0.08))
                )
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(snippet.title.isEmpty ? "Untitled" : snippet.title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)

                    if snippet.isScript {
                        Text("SCRIPT")
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .foregroundStyle(isSelected ? .white.opacity(0.7) : .green)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(isSelected ? .white.opacity(0.15) : SwiftUI.Color.green.opacity(0.12))
                            .clipShape(Capsule())
                    } else if snippet.hasVariables {
                        Text("%VAR")
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .foregroundStyle(isSelected ? .white.opacity(0.7) : .orange)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(isSelected ? .white.opacity(0.15) : SwiftUI.Color.orange.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }

                if !snippet.preview.isEmpty {
                    Text(snippet.preview)
                        .font(.system(size: 10))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            isSelected
                ? AnyShapeStyle(SwiftUI.Color.accentColor.opacity(0.75))
                : AnyShapeStyle(SwiftUI.Color.clear)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedID = snippet.id
        }
        .onTapGesture(count: 2) {
            viewModel.selectedID = snippet.id
            viewModel.pasteSnippet(withID: snippet.id)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 14) {
            kbHint("\u{23CE}", "open/paste")
            kbHint("\u{2190}\u{2192}", "collapse/expand")
            kbHint("\u{2191}\u{2193}", "navigate")
            kbHint("esc", "close")
            Spacer()
            Text("\(viewModel.totalSnippetCount) snippets")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
    }

    private func kbHint(_ key: String, _ label: String) -> some View {
        KeyboardHintView(key: key, label: label)
    }
}

// MARK: - Window Controller

class SnippetPickerWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SnippetPickerWindowController()

    private init() {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 460),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false

        super.init(window: panel)
        panel.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func toggle(filterFolderID: String? = nil) {
        if window?.isVisible == true {
            dismiss()
        } else {
            show(filterFolderID: filterFolderID)
        }
    }

    func show(filterFolderID: String? = nil) {
        guard let panel = window else { return }

        let hostView = NSHostingView(rootView: SnippetPickerPanelView(
            filterFolderID: filterFolderID,
            onDismiss: { [weak self] in self?.dismiss() }
        ).defaultAppStorage(AppEnvironment.current.defaults))
        hostView.frame = NSRect(x: 0, y: 0, width: 440, height: 460)
        panel.contentView = hostView
        // Ensure hosting view layer is transparent after being added to window
        DispatchQueue.main.async {
            hostView.wantsLayer = true
            hostView.layer?.backgroundColor = .clear
            hostView.layer?.isOpaque = false
        }
        panel.setContentSize(NSSize(width: 440, height: 460))

        if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main {
            let screenFrame = screen.visibleFrame
            let originX = screenFrame.midX - 220
            let originY = screenFrame.midY - 230 + screenFrame.height * 0.06
            panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        }

        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// A vault unlocked here is for this picker session only; a vault script relocks once its output is pasted.
    func dismiss(relocking: Bool = true) {
        window?.orderOut(nil)
        window?.contentView = nil
        if relocking { VaultAuthService.shared.lockAll() }
    }

    func dismissAndPaste() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            AppEnvironment.current.pasteService.paste()
        }
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
    }
}
