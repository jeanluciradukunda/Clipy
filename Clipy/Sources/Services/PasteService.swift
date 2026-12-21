//
//  PasteService.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//
//  Created by Econa77 on 2016/11/23.
//
//  Copyright © 2015-2018 Clipy Project.
//

import Foundation
import Cocoa
import Sauce

final class PasteService {

    // MARK: - Properties
    fileprivate let lock = NSRecursiveLock(name: "com.clipy-app.Clipy.Pastable")
    let pasteboard: NSPasteboard
    /// Tests use it to change the pasteboard from another owner mid-rewrite.
    var plainTextRewriteHook: ((PlainTextRewriteStage) -> Void)?
    private var plainTextProvider: OwnedStringProvider?
    fileprivate var isPastePlainText: Bool {
        guard AppEnvironment.current.defaults.bool(forKey: Constants.Beta.pastePlainText) else { return false }

        let modifierSetting = AppEnvironment.current.defaults.integer(forKey: Constants.Beta.pastePlainTextModifier)
        return isPressedModifier(modifierSetting)
    }
    fileprivate var isDeleteHistory: Bool {
        guard AppEnvironment.current.defaults.bool(forKey: Constants.Beta.deleteHistory) else { return false }

        let modifierSetting = AppEnvironment.current.defaults.integer(forKey: Constants.Beta.deleteHistoryModifier)
        return isPressedModifier(modifierSetting)
    }
    fileprivate var isPasteAndDeleteHistory: Bool {
        guard AppEnvironment.current.defaults.bool(forKey: Constants.Beta.pasteAndDeleteHistory) else { return false }

        let modifierSetting = AppEnvironment.current.defaults.integer(forKey: Constants.Beta.pasteAndDeleteHistoryModifier)
        return isPressedModifier(modifierSetting)
    }

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    // MARK: - Modifiers
    private func isPressedModifier(_ flag: Int) -> Bool {
        let flags = NSEvent.modifierFlags
        if flag == 0 && flags.contains(.command) {
            return true
        } else if flag == 1 && flags.contains(.shift) {
            return true
        } else if flag == 2 && flags.contains(.control) {
            return true
        } else if flag == 3 && flags.contains(.option) {
            return true
        }
        return false
    }
}

// MARK: - Copy
extension PasteService {
    func paste(with clip: CPYClip) {
        guard !clip.isInvalidated else { return }
        guard let data = NSKeyedUnarchiver.unarchiveObject(withFile: clip.dataPath) as? CPYClipData else { return }

        let isPastePlainText = self.isPastePlainText
        let isPasteAndDeleteHistory = self.isPasteAndDeleteHistory
        let isDeleteHistory = self.isDeleteHistory
        guard isPastePlainText || isPasteAndDeleteHistory || isDeleteHistory else {
            copyToPasteboard(with: clip)
            paste()
            return
        }

        if isPasteAndDeleteHistory {
            AppEnvironment.current.clipService.incrementChangeCount()
        }
        if isPastePlainText {
            copyToPasteboard(with: data.stringValue)
            paste()
        } else if isPasteAndDeleteHistory {
            copyToPasteboard(with: clip)
            paste()
        }
        if isDeleteHistory || isPasteAndDeleteHistory {
            AppEnvironment.current.clipService.delete(with: clip)
        }
    }

    /// `concealed` adds the nspasteboard.org Concealed marker, so Clipy's own history and other clipboard managers
    /// that honour it skip the write (used for vault snippets).
    func copyToPasteboard(with string: String, concealed: Bool = false) {
        lock.lock(); defer { lock.unlock() }

        let types: [NSPasteboard.PasteboardType] = concealed ? [.clipyString, Self.concealedType] : [.clipyString]
        pasteboard.declareTypes(types, owner: nil)
        pasteboard.setString(string, forType: .clipyString)
    }

    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    enum PlainTextRewriteStage { case beforeClear, afterClear, beforeWrite }

    /// Strips the formatting from what is on the pasteboard. A password manager's private markers stay on the
    /// rewrite: without them the rewrite is a new, unmarked change that history would capture. Returns false, and
    /// the caller must not paste, when another app changed the pasteboard during the rewrite.
    @discardableResult
    func rewriteAsPlainText() -> Bool {
        lock.lock(); defer { lock.unlock() }

        let readCount = pasteboard.changeCount
        let types = pasteboard.types
        // The read comes first: on Clipy's own last rewrite it is what makes the old provider hand its text over
        let string = pasteboard.string(forType: .string)
        plainTextProvider?.release()
        plainTextProvider = nil
        guard let types, let string else { return false }
        // The text is never written, only promised: it is handed over while the clear below is still the
        // pasteboard's latest change, so if another app's copy lands at any point, our item can no longer yield it.
        let provider = OwnedStringProvider(string: string, pasteboard: pasteboard)
        plainTextProvider = provider
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        types.filter { ClipService.privateMarkerTypes.contains($0) }.forEach { item.setData(Data(), forType: $0) }
        plainTextRewriteHook?(.beforeClear)
        guard pasteboard.changeCount == readCount else { return provider.release() }
        provider.ownedChangeCount = pasteboard.clearContents()
        plainTextRewriteHook?(.afterClear)
        guard pasteboard.changeCount == provider.ownedChangeCount else { return provider.release() }
        plainTextRewriteHook?(.beforeWrite)
        guard pasteboard.writeObjects([item]), pasteboard.changeCount == provider.ownedChangeCount else { return provider.release() }
        return true
    }

    /// Whether the last rewrite still holds its text in memory, for tests.
    var holdsPlainTextPayload: Bool { plainTextProvider?.holdsPayload ?? false }

    func copyToPasteboard(with clip: CPYClip) {
        lock.lock(); defer { lock.unlock() }

        guard let data = NSKeyedUnarchiver.unarchiveObject(withFile: clip.dataPath) as? CPYClipData else { return }

        if isPastePlainText {
            copyToPasteboard(with: data.stringValue)
            return
        }

        let types = data.types
        pasteboard.declareTypes(types, owner: nil)
        types.forEach { type in
            if type.isStringType() {
                pasteboard.setString(data.stringValue, forType: type)
            } else if type.isRTFDType() {
                guard let rtfData = data.RTFData else { return }
                pasteboard.setData(rtfData, forType: type)
            } else if type.isRTFType() {
                guard let rtfData = data.RTFData else { return }
                pasteboard.setData(rtfData, forType: type)
            } else if type.isPDFType() {
                guard let pdfData = data.PDF, let pdfRep = NSPDFImageRep(data: pdfData) else { return }
                pasteboard.setData(pdfRep.pdfRepresentation, forType: type)
            } else if type.isFilenamesType() {
                let fileNames = data.fileNames
                pasteboard.setPropertyList(fileNames, forType: type)
            } else if type.isURLType() {
                let url = data.URLs
                pasteboard.setPropertyList(url, forType: type)
            } else if type.isTIFFType() {
                guard let image = data.image, let imageData = image.tiffRepresentation else { return }
                pasteboard.setData(imageData, forType: type)
            }
        }
    }
}

// MARK: - Ephemeral Paste
extension PasteService {
    /// Paste a string ephemerally — it goes to the pasteboard and triggers ⌘V,
    /// but ClipService will NOT store it in history. Optionally auto-clears the
    /// pasteboard after a delay.
    func pasteEphemeral(with string: String, concealed: Bool = false) {
        copyToPasteboard(with: string, concealed: concealed)
        // After the write: writing bumps the change count the skip token must match
        AppEnvironment.current.clipService.skipNextCapture()
        let ephemeralChangeCount = pasteboard.changeCount
        paste()

        // Auto-clear pasteboard after configured delay
        let clearDelay = AppEnvironment.current.defaults.integer(forKey: Constants.UserDefaults.ephemeralAutoClearSeconds)
        if clearDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(clearDelay)) { [pasteboard] in
                // Only clear if the pasteboard has not changed since we wrote the ephemeral content
                if pasteboard.changeCount == ephemeralChangeCount {
                    pasteboard.clearContents()
                    AppEnvironment.current.clipService.skipNextCapture()
                }
            }
        }
    }
}

// MARK: - Paste
extension PasteService {
    func paste() {
        guard AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.inputPasteCommand) else { return }

        // If accessibility isn't granted, the content is already on the clipboard —
        // the user can ⌘V manually. Don't block with an alert on every paste.
        guard AppEnvironment.current.accessibilityService.isAccessibilityEnabled(isPrompt: false) else {
            // Silently skip the simulated ⌘V — clipboard already has the content.
            // Only prompt once at launch (handled in AppDelegate.applicationDidFinishLaunching).
            return
        }

        let vKeyCode = Sauce.shared.keyCode(by: .v)
        DispatchQueue.main.async {
            let source = CGEventSource(stateID: .combinedSessionState)
            source?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents], state: .eventSuppressionStateSuppressionInterval)
            let keyVDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
            keyVDown?.flags = .maskCommand
            let keyVUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
            keyVUp?.flags = .maskCommand
            keyVDown?.post(tap: .cgAnnotatedSessionEventTap)
            keyVUp?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}

/// Hands its text to the pasteboard only while the pasteboard is still at the change Clipy made.
/// The text is dropped once handed over, once ownership is lost, and when the pasteboard is done with the provider.
private final class OwnedStringProvider: NSObject, NSPasteboardItemDataProvider {
    private let lock = NSLock()
    private var string: String?
    let pasteboard: NSPasteboard
    var ownedChangeCount = -1

    init(string: String, pasteboard: NSPasteboard) {
        self.string = string
        self.pasteboard = pasteboard
    }

    var holdsPayload: Bool {
        lock.lock(); defer { lock.unlock() }
        return string != nil
    }

    /// Returns false, so a failed rewrite can release and report in one step.
    @discardableResult
    func release() -> Bool {
        lock.lock(); defer { lock.unlock() }
        string = nil
        return false
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        lock.lock()
        let payload = string
        string = nil
        lock.unlock()
        guard type == .string, let payload, self.pasteboard.changeCount == ownedChangeCount else { return }
        item.setString(payload, forType: .string)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        release()
    }
}
