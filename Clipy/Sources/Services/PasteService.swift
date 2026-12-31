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
    /// Tests use it to copy something between an ephemeral write and its paste.
    var ephemeralWriteHook: (() -> Void)?
    /// Tests use it to copy something between the auto-clear's two checks.
    var autoClearCheckHook: (() -> Void)?
    /// Tests use it to copy something just after the auto-clear.
    var autoClearHook: (() -> Void)?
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
    /// `ephemeralID` adds the Transient marker and the ID, so history and collect skip this very write, and the
    /// auto-clear can tell it is still the one on the pasteboard.
    /// Returns the change count of this write.
    @discardableResult
    func copyToPasteboard(with string: String, concealed: Bool = false, ephemeralID: Data? = nil) -> Int {
        lock.lock(); defer { lock.unlock() }

        var types: [NSPasteboard.PasteboardType] = concealed ? [.clipyString, Self.concealedType] : [.clipyString]
        if ephemeralID != nil { types += [Self.transientType, Self.ephemeralIDType] }
        let revision = pasteboard.declareTypes(types, owner: nil)
        pasteboard.setString(string, forType: .clipyString)
        if let ephemeralID {
            pasteboard.setData(Data(), forType: Self.transientType)
            pasteboard.setData(ephemeralID, forType: Self.ephemeralIDType)
        }
        return revision
    }

    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let ephemeralIDType = NSPasteboard.PasteboardType("com.clipy-app.Clipy.ephemeral-id")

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
        let ephemeralID = Data(UUID().uuidString.utf8)
        let revision = copyToPasteboard(with: string, concealed: concealed, ephemeralID: ephemeralID)
        ephemeralWriteHook?()
        paste()

        // Auto-clear pasteboard after configured delay
        let clearDelay = AppEnvironment.current.defaults.integer(forKey: Constants.UserDefaults.ephemeralAutoClearSeconds)
        if clearDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(clearDelay)) { [weak self, pasteboard] in
                // Only this very write. The revision is read last: a copy that restores the ID between the two reads has a newer one
                guard pasteboard.data(forType: Self.ephemeralIDType) == ephemeralID else { return }
                self?.autoClearCheckHook?()
                guard pasteboard.changeCount == revision else { return }
                pasteboard.clearContents()
                self?.autoClearHook?()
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
