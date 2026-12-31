//
//  AppDelegate.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//
//  Created by Econa77 on 2015/06/21.
//
//  Copyright © 2015-2018 Clipy Project.
//

import Cocoa
import Combine
import RealmSwift
import TipKit
import Magnet
import ServiceManagement
import os.log

private let logger = Logger(subsystem: "com.clipy-app.Clipy", category: "App")

@NSApplicationMain
class AppDelegate: NSObject, NSMenuItemValidation {

    // MARK: - Properties
    private var cancellables = Set<AnyCancellable>()
    private var screenshotTask: Task<Void, Never>?

    // MARK: - Init
    override func awakeFromNib() {
        super.awakeFromNib()
        if TestIsolation.isRunningTests {
            Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: TestIsolation.suiteName)
            return
        }
        Realm.migration()
    }

    // MARK: - NSMenuItem Validation
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(AppDelegate.clearAllHistory) {
            guard let realm = Realm.safeInstance() else { return false }
            return !realm.objects(CPYClip.self).isEmpty
        }
        return true
    }

    // MARK: - Class Methods
    static func storeTypesDictinary() -> [String: NSNumber] {
        var storeTypes = [String: NSNumber]()
        CPYClipData.availableTypesString.forEach { storeTypes[$0] = NSNumber(value: true) }
        return storeTypes
    }

    // MARK: - Menu Actions
    @objc func showPreferenceWindow() {
        ModernPreferencesWindowController.shared.showWindow(self)
    }

    @objc func showSnippetEditorWindow() {
        ModernSnippetsWindowController.shared.showWindow(self)
    }

    @objc func showSearchPanel() {
        ClipSearchWindowController.shared.show()
    }

    @objc func pasteAsPlainText() {
        let pasteboard = NSPasteboard.general
        guard let string = pasteboard.string(forType: .string) else { return }
        // Re-set as plain text only, stripping all formatting
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
        AppEnvironment.current.pasteService.paste()
    }

    @objc func startCollectMode() {
        ClipboardQueueService.shared.startCollecting()
    }

    @objc func stopCollectMode() {
        ClipboardQueueService.shared.stopCollecting()
    }

    @objc func pasteCollectedItems() {
        ClipboardQueueService.shared.pasteMerged()
    }

    @objc func terminate() {
        terminateApplication()
    }

    @objc func clearAllHistory() {
        let isShowAlert = AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.showAlertBeforeClearHistory)
        if isShowAlert {

            let alert = NSAlert()
            alert.messageText = L10n.clearHistory
            alert.informativeText = L10n.areYouSureYouWantToClearYourClipboardHistory
            alert.addButton(withTitle: L10n.clearHistory)
            alert.addButton(withTitle: L10n.cancel)
            alert.showsSuppressionButton = true

            NSApp.activate(ignoringOtherApps: true)

            let result = alert.runModal()
            if result != NSApplication.ModalResponse.alertFirstButtonReturn { return }

            if alert.suppressionButton?.state == NSControl.StateValue.on {
                AppEnvironment.current.defaults.set(false, forKey: Constants.UserDefaults.showAlertBeforeClearHistory)
            }
        }

        AppEnvironment.current.clipService.clearAll()
    }

    @objc func selectClipMenuItem(_ sender: NSMenuItem) {
        guard let primaryKey = sender.representedObject as? String else {
            NSSound.beep()
            return
        }
        guard let realm = Realm.safeInstance() else {
            NSSound.beep()
            return
        }
        guard let clip = realm.object(ofType: CPYClip.self, forPrimaryKey: primaryKey) else {
            NSSound.beep()
            return
        }

        MainActor.assumeIsolated { UsageMetricsService.shared.track(.pasteFromMenu) }
        AppEnvironment.current.pasteService.paste(with: clip)
    }

    @objc func selectSnippetMenuItem(_ sender: AnyObject) {
        guard let primaryKey = sender.representedObject as? String else {
            NSSound.beep()
            return
        }
        guard let realm = Realm.safeInstance() else {
            NSSound.beep()
            return
        }
        guard let snippet = realm.object(ofType: CPYSnippet.self, forPrimaryKey: primaryKey),
              MainActor.assumeIsolated({ VaultAuthService.shared.allows(snippet) }) else {
            NSSound.beep()
            return
        }

        switch snippet.type {
        case .plainText:
            let processed = SnippetVariableProcessor.process(snippet.content)
            AppEnvironment.current.pasteService.copyToPasteboard(with: processed.text, concealed: snippet.isInVault || processed.isPrivate)
            AppEnvironment.current.pasteService.paste()
        case .script:
            let script = snippet.content
            let shell = snippet.scriptShell
            let timeout = TimeInterval(snippet.scriptTimeout)
            let ephemeral = snippet.isEphemeral
            let concealed = snippet.isInVault
            let vaultFolderID = snippet.folder.flatMap { $0.isVault ? $0.identifier : nil }
            let generation = MainActor.assumeIsolated { VaultAuthService.shared.lockGeneration }
            ScriptExecutionService.execute(script: script, shell: shell, timeout: timeout) { result in
                if let vaultFolderID,
                   !MainActor.assumeIsolated({ VaultAuthService.shared.isStillUnlocked(vaultFolderID, since: generation) }) {
                    return
                }
                if result.timedOut {
                    Self.showScriptError("Script timed out after \(Int(timeout))s")
                } else if result.exitCode != 0 {
                    let detail = result.error ?? "No error output"
                    Self.showScriptError("Script failed (exit \(result.exitCode)): \(detail)")
                } else if ephemeral {
                    AppEnvironment.current.pasteService.pasteEphemeral(with: result.output, concealed: concealed || result.clipboardWasPrivate)
                } else {
                    AppEnvironment.current.pasteService.copyToPasteboard(with: result.output, concealed: concealed || result.clipboardWasPrivate)
                    AppEnvironment.current.pasteService.paste()
                }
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

    func terminateApplication() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Login Item Methods
    /// Clipy Dev runs from a build folder: it never asks to launch at login, and it changes the login
    /// item only when the setting is toggled, so launching a build never replaces an existing one.
    static var appliesLoginItemAtLaunch: Bool {
        #if DEBUG
            return false
        #else
            return true
        #endif
    }

    private func promptToAddLoginItems() {
        let alert = NSAlert()
        alert.messageText = L10n.launchClipyOnSystemStartup
        alert.informativeText = L10n.youCanChangeThisSettingInThePreferencesIfYouWant
        alert.addButton(withTitle: L10n.launchOnSystemStartup)
        alert.addButton(withTitle: L10n.donTLaunch)
        alert.showsSuppressionButton = true
        NSApp.activate(ignoringOtherApps: true)

        if alert.runModal() == NSApplication.ModalResponse.alertFirstButtonReturn {
            AppEnvironment.current.defaults.set(true, forKey: Constants.UserDefaults.loginItem)
            reflectLoginItemState()
        }
        if alert.suppressionButton?.state == NSControl.StateValue.on {
            AppEnvironment.current.defaults.set(true, forKey: Constants.UserDefaults.suppressAlertForLoginItem)
        }
    }

    private func toggleAddingToLoginItems(_ isEnable: Bool) {
        do {
            if isEnable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            logger.error("Failed to update login item: \(error.localizedDescription)")
        }
    }

    private func reflectLoginItemState() {
        let isInLoginItems = AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.loginItem)
        toggleAddingToLoginItems(isInLoginItems)
    }
}

// MARK: - NSApplication Delegate
extension AppDelegate: NSApplicationDelegate {

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        guard !TestIsolation.isRunningTests else { return }
        // Environments
        AppEnvironment.replaceCurrent(environment: AppEnvironment.fromStorage())
        // UserDefaults
        CPYUtilities.registerUserDefaultKeys()
        // Before the clean-up starts, so it never sees the moved files as orphans
        if let realm = Realm.safeInstance() {
            let legacyFolder = (CPYUtilities.applicationSupportFolder() as NSString).deletingLastPathComponent
                + "/" + LegacyClipFolderMigration.legacyFolderName
            LegacyClipFolderMigration.relocate(in: realm, legacyFolder: legacyFolder, folder: CPYUtilities.applicationSupportFolder())
            do {
                try SnippetTemplateLibrary.upgradeRetiredBodies(in: realm)
            } catch {
                logger.error("Retired snippet upgrade failed: \(error.localizedDescription)")
            }
        }
        // Check Accessibility Permission
        AppEnvironment.current.accessibilityService.isAccessibilityEnabled(isPrompt: true)

        // Show Login Item
        if Self.appliesLoginItemAtLaunch && !AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.loginItem) && !AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.suppressAlertForLoginItem) {
            promptToAddLoginItems()
        }

        // Binding Events
        bind()

        // Services
        AppEnvironment.current.clipService.startMonitoring()
        AppEnvironment.current.dataCleanService.startMonitoring()
        AppEnvironment.current.excludeAppService.startMonitoring()
        AppEnvironment.current.hotKeyService.setupDefaultHotKeys()

        // Managers
        AppEnvironment.current.menuManager.setup()

        // Initialize collect mode indicator (observes queue state)
        _ = CollectModeIndicatorController.shared

        // TipKit onboarding — show max one tip per week to avoid overwhelming new users
        try? Tips.configure([.displayFrequency(.weekly)])

        #if DEBUG
        logger.info("Clipy Dev (debug build) launched")
        #else
        logger.info("Clipy launched successfully")
        #endif
    }

}

// MARK: - Bind
private extension AppDelegate {
    func bind() {
        // Login Item
        AppEnvironment.current.defaults
            .publisher(for: \.clipyLoginItem)
            .dropFirst(Self.appliesLoginItemAtLaunch ? 0 : 1)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reflectLoginItemState()
            }
            .store(in: &cancellables)

        // Screenshot observation (beta feature)
        let observeScreenshot = AppEnvironment.current.defaults.bool(forKey: Constants.Beta.observerScreenshot)
        if observeScreenshot {
            startScreenshotObservation()
        }

        AppEnvironment.current.defaults
            .publisher(for: \.clipyObserveScreenshot)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                if enabled {
                    self?.startScreenshotObservation()
                } else {
                    self?.screenshotTask?.cancel()
                    self?.screenshotTask = nil
                }
            }
            .store(in: &cancellables)
    }

    func startScreenshotObservation() {
        guard screenshotTask == nil else { return }
        // Monitor pasteboard for screenshot images (simplifies the old Screeen/RxScreeen dependency)
        // Screenshots are already captured via the clipboard monitor in ClipService.
        // This additional observer watches for screenshot files saved to disk.
        screenshotTask = Task { [weak self] in
            let screenshotDir = (NSHomeDirectory() as NSString).appendingPathComponent("Desktop")
            guard let self = self else { return }

            let fileDescriptor = open(screenshotDir, O_EVTONLY)
            guard fileDescriptor >= 0 else { return }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fileDescriptor,
                eventMask: .write,
                queue: .global()
            )

            source.setEventHandler {
                // When a new file appears on Desktop, check if it's a screenshot
                if let contents = try? FileManager.default.contentsOfDirectory(atPath: screenshotDir) {
                    let screenshotFiles = contents.filter { $0.hasPrefix("Screenshot") || $0.hasPrefix("Screen Shot") }
                    if let latest = screenshotFiles.sorted().last {
                        let path = (screenshotDir as NSString).appendingPathComponent(latest)
                        if let image = NSImage(contentsOfFile: path) {
                            DispatchQueue.main.async {
                                AppEnvironment.current.clipService.create(with: image)
                            }
                        }
                    }
                }
            }

            source.setCancelHandler {
                close(fileDescriptor)
            }

            source.resume()

            // Keep alive until cancelled
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
            }
            source.cancel()
        }
    }
}

// MARK: - UserDefaults KVO Bridge
private extension UserDefaults {
    @objc var clipyLoginItem: Bool {
        return bool(forKey: Constants.UserDefaults.loginItem)
    }
    @objc var clipyObserveScreenshot: Bool {
        return bool(forKey: Constants.Beta.observerScreenshot)
    }
}
