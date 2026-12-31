import Quick
import Nimble
import Magnet
import Carbon
@testable import Clipy

// swiftlint:disable function_body_length

class HotKeyServiceSpec: QuickSpec {
    override class func spec() {

        beforeEach {
            AppEnvironment.current.defaults.set(false, forKey: Constants.Developer.hotkeysDisabled)
        }

        afterEach {
            AppEnvironment.current.defaults.removeObject(forKey: Constants.Developer.hotkeysDisabled)
        }

        describe("Debug defaults") {
            it("starts Clipy Dev with its global hotkeys off") {
                let defaults = UserDefaults(suiteName: "HotKeyServiceSpec.debugDefaults")!
                AppEnvironment.push(defaults: defaults)
                defer { AppEnvironment.popLast() }

                CPYUtilities.registerUserDefaultKeys()

                expect(defaults.bool(forKey: Constants.Developer.hotkeysDisabled)) == true
            }

            it("keeps a Dev build's saved shortcuts on at the next launch") {
                let suiteName = "HotKeyServiceSpec.savedShortcuts.\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suiteName)!
                defer { defaults.removePersistentDomain(forName: suiteName) }
                defaults.set(KeyCombo(QWERTYKeyCode: 9, carbonModifiers: 768)?.archive(), forKey: Constants.HotKey.historyKeyCombo)
                AppEnvironment.push(defaults: defaults)
                defer { AppEnvironment.popLast() }

                CPYUtilities.registerUserDefaultKeys()

                expect(defaults.bool(forKey: Constants.Developer.hotkeysDisabled)) == false
            }
        }

        describe("Migrate HotKey") {

            beforeEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.UserDefaults.hotKeys)
                defaults.removeObject(forKey: Constants.HotKey.migrateNewKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.mainKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.historyKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.snippetKeyCombo)
                defaults.synchronize()
            }

            it("Migrate default settings") {
                let service = HotKeyService()
                expect(service.mainKeyCombo).to(beNil())
                expect(service.historyKeyCombo).to(beNil())
                expect(service.snippetKeyCombo).to(beNil())

                let defaults = AppEnvironment.current.defaults

                expect(defaults.bool(forKey: Constants.HotKey.migrateNewKeyCombo)) == false
                service.setupDefaultHotKeys()
                expect(defaults.bool(forKey: Constants.HotKey.migrateNewKeyCombo)) == true

                expect(service.mainKeyCombo).to(beNil())

                expect(service.historyKeyCombo).toNot(beNil())
                expect(service.historyKeyCombo?.QWERTYKeyCode) == 9
                expect(service.historyKeyCombo?.modifiers) == 768
                expect(service.historyKeyCombo?.doubledModifiers) == false
                expect(service.historyKeyCombo?.keyEquivalent.uppercased()) == "V"

                expect(service.snippetKeyCombo).toNot(beNil())
                expect(service.snippetKeyCombo?.QWERTYKeyCode) == 11
                expect(service.snippetKeyCombo?.modifiers) == 768
                expect(service.snippetKeyCombo?.doubledModifiers) == false
                expect(service.snippetKeyCombo?.keyEquivalent.uppercased()) == "B"
            }

            it("keeps a saved shortcut and leaves the other slots empty in Clipy Dev") {
                let defaults = AppEnvironment.current.defaults
                defaults.set(KeyCombo(QWERTYKeyCode: 4, carbonModifiers: 2304)?.archive(), forKey: Constants.HotKey.historyKeyCombo)

                let service = HotKeyService()
                service.setupDefaultHotKeys()

                expect(service.historyKeyCombo?.QWERTYKeyCode) == 4
                expect(service.historyKeyCombo?.modifiers) == 2304
                expect(service.snippetKeyCombo).to(beNil())
                expect(service.mainKeyCombo).to(beNil())
            }

            it("Migrate customize settings") {
                let service = HotKeyService()
                expect(service.mainKeyCombo).to(beNil())
                expect(service.historyKeyCombo).to(beNil())
                expect(service.snippetKeyCombo).to(beNil())

                let defaults = AppEnvironment.current.defaults
                let defaultKeyCombos: [String: Any] = [Constants.Menu.clip: ["keyCode": 0, "modifiers": 4352],
                                                       Constants.Menu.history: ["keyCode": 9, "modifiers": 768],
                                                       Constants.Menu.snippet: ["keyCode": 11, "modifiers": 4352]]
                defaults.register(defaults: [Constants.UserDefaults.hotKeys: defaultKeyCombos])
                defaults.synchronize()

                expect(defaults.bool(forKey: Constants.HotKey.migrateNewKeyCombo)) == false
                service.setupDefaultHotKeys()
                expect(defaults.bool(forKey: Constants.HotKey.migrateNewKeyCombo)) == true

                expect(service.mainKeyCombo).toNot(beNil())
                expect(service.mainKeyCombo?.QWERTYKeyCode) == 0
                expect(service.mainKeyCombo?.modifiers) == 4352
                expect(service.mainKeyCombo?.doubledModifiers) == false
                expect(service.mainKeyCombo?.keyEquivalent.uppercased()) == "A"

                expect(service.historyKeyCombo).toNot(beNil())
                expect(service.historyKeyCombo?.QWERTYKeyCode) == 9
                expect(service.historyKeyCombo?.modifiers) == 768
                expect(service.historyKeyCombo?.doubledModifiers) == false
                expect(service.historyKeyCombo?.keyEquivalent.uppercased()) == "V"

                expect(service.snippetKeyCombo).toNot(beNil())
                expect(service.snippetKeyCombo?.QWERTYKeyCode) == 11
                expect(service.snippetKeyCombo?.modifiers) == 4352
                expect(service.snippetKeyCombo?.doubledModifiers) == false
                expect(service.snippetKeyCombo?.keyEquivalent.uppercased()) == "B"
            }

            afterEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.UserDefaults.hotKeys)
                defaults.removeObject(forKey: Constants.HotKey.migrateNewKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.mainKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.historyKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.snippetKeyCombo)
                defaults.synchronize()
            }
        }

        describe("Save HotKey") {

            beforeEach {
                let defaults = AppEnvironment.current.defaults
                defaults.set(true, forKey: Constants.HotKey.migrateNewKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.mainKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.historyKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.snippetKeyCombo)
                defaults.synchronize()
            }

            it("Save key combos") {
                let service = HotKeyService()
                expect(service.mainKeyCombo).to(beNil())
                expect(service.historyKeyCombo).to(beNil())
                expect(service.snippetKeyCombo).to(beNil())

                let defautls = AppEnvironment.current.defaults
                expect(defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.mainKeyCombo)).to(beNil())
                expect(defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.historyKeyCombo)).to(beNil())
                expect(defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.snippetKeyCombo)).to(beNil())

                service.setupDefaultHotKeys()
                expect(service.mainKeyCombo).to(beNil())
                expect(service.historyKeyCombo).to(beNil())
                expect(service.snippetKeyCombo).to(beNil())

                let mainKeyCombo = KeyCombo(QWERTYKeyCode: 9, carbonModifiers: 768)
                let historyKeyCombo = KeyCombo(doubledCocoaModifiers: .command)
                let snippetKeyCombo = KeyCombo(QWERTYKeyCode: 0, cocoaModifiers: .shift)

                service.change(with: .main, keyCombo: mainKeyCombo)
                service.change(with: .history, keyCombo: historyKeyCombo)
                service.change(with: .snippet, keyCombo: snippetKeyCombo)

                let savedMainKeyCombo = defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.mainKeyCombo)
                let savedHistoryKeyCombo = defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.historyKeyCombo)
                let savedSnippetKeyCombo = defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.snippetKeyCombo)

                expect(savedMainKeyCombo).toNot(beNil())
                expect(savedMainKeyCombo?.QWERTYKeyCode) == 9
                expect(savedMainKeyCombo?.modifiers) == 768
                expect(savedMainKeyCombo?.doubledModifiers) == false
                expect(savedMainKeyCombo?.keyEquivalent.uppercased()) == "V"

                expect(savedHistoryKeyCombo).toNot(beNil())
                expect(savedHistoryKeyCombo?.QWERTYKeyCode) == 0
                expect(savedHistoryKeyCombo?.modifiers) == cmdKey
                expect(savedHistoryKeyCombo?.doubledModifiers) == true
                expect(savedHistoryKeyCombo?.keyEquivalent.uppercased()) == ""

                expect(savedSnippetKeyCombo).toNot(beNil())
                expect(savedSnippetKeyCombo?.QWERTYKeyCode) == 0
                expect(savedSnippetKeyCombo?.modifiers) == shiftKey
                expect(savedSnippetKeyCombo?.doubledModifiers) == false
                expect(savedSnippetKeyCombo?.keyEquivalent.uppercased()) == "A"

                service.change(with: .main, keyCombo: nil)
                expect(service.mainKeyCombo).to(beNil())
                expect(defautls.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.mainKeyCombo)).to(beNil())
            }

            it("Unarchive saved key combos") {
                let mainKeyCombo = KeyCombo(QWERTYKeyCode: 9, carbonModifiers: 768)
                let historyKeyCombo = KeyCombo(doubledCocoaModifiers: .command)
                let snippetKeyCombo = KeyCombo(QWERTYKeyCode: 0, cocoaModifiers: .shift)

                let defaults = AppEnvironment.current.defaults
                defaults.setArchiveData(mainKeyCombo!, forKey: Constants.HotKey.mainKeyCombo)
                defaults.setArchiveData(historyKeyCombo!, forKey: Constants.HotKey.historyKeyCombo)
                defaults.setArchiveData(snippetKeyCombo!, forKey: Constants.HotKey.snippetKeyCombo)

                let service = HotKeyService()
                expect(service.mainKeyCombo).to(beNil())
                expect(service.historyKeyCombo).to(beNil())
                expect(service.snippetKeyCombo).to(beNil())

                service.setupDefaultHotKeys()

                expect(service.mainKeyCombo).toNot(beNil())
                expect(service.mainKeyCombo?.QWERTYKeyCode) == 9
                expect(service.mainKeyCombo?.modifiers) == 768
                expect(service.mainKeyCombo?.doubledModifiers) == false
                expect(service.mainKeyCombo?.keyEquivalent.uppercased()) == "V"

                expect(service.historyKeyCombo).toNot(beNil())
                expect(service.historyKeyCombo?.QWERTYKeyCode) == 0
                expect(service.historyKeyCombo?.modifiers) == cmdKey
                expect(service.historyKeyCombo?.doubledModifiers) == true
                expect(service.historyKeyCombo?.keyEquivalent.uppercased()) == ""

                expect(service.snippetKeyCombo).toNot(beNil())
                expect(service.snippetKeyCombo?.QWERTYKeyCode) == 0
                expect(service.snippetKeyCombo?.modifiers) == shiftKey
                expect(service.snippetKeyCombo?.doubledModifiers) == false
                expect(service.snippetKeyCombo?.keyEquivalent.uppercased()) == "A"
            }

            afterEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.UserDefaults.hotKeys)
                defaults.removeObject(forKey: Constants.HotKey.migrateNewKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.mainKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.historyKeyCombo)
                defaults.removeObject(forKey: Constants.HotKey.snippetKeyCombo)
                defaults.synchronize()
            }
        }

        describe("Key comobos") {
            it("Default key combos") {
                let keyCombos = HotKeyService.defaultKeyCombos
                let mainCombos = keyCombos[Constants.Menu.clip] as? [String: Int]
                let historyCombos = keyCombos[Constants.Menu.history] as? [String: Int]
                let snippetCombos = keyCombos[Constants.Menu.snippet] as? [String: Int]

                expect(mainCombos).to(beNil())

                expect(historyCombos?["keyCode"]) == 9
                expect(historyCombos?["modifiers"]) == 768

                expect(snippetCombos?["keyCode"]) == 11
                expect(snippetCombos?["modifiers"]) == 768
            }
        }

        describe("Clear History HotKey") {
            beforeEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.HotKey.clearHistoryKeyCombo)
                defaults.synchronize()
            }

            it("Add and remove clear history hokey") {
                let service = HotKeyService()

                expect(service.clearHistoryKeyCombo).to(beNil())

                let keyCombo = KeyCombo(QWERTYKeyCode: 10, carbonModifiers: cmdKey)
                service.changeClearHistoryKeyCombo(keyCombo)

                expect(service.clearHistoryKeyCombo).toNot(beNil())
                expect(service.clearHistoryKeyCombo) == keyCombo

                let savedData = AppEnvironment.current.defaults.object(forKey: Constants.HotKey.clearHistoryKeyCombo) as? Data
                let savedKeyCombo = NSKeyedUnarchiver.unarchiveObject(with: savedData!) as? KeyCombo
                expect(savedKeyCombo) == keyCombo

                service.changeClearHistoryKeyCombo(nil)
                expect(service.clearHistoryKeyCombo).to(beNil())
            }

            afterEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.HotKey.clearHistoryKeyCombo)
                defaults.synchronize()
            }
        }

        describe("Folder HotKey") {
            beforeEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.HotKey.folderKeyCombos)
                defaults.synchronize()
            }

            it("Add and Remove folder hotkey") {
                let service = HotKeyService()

                let identifier = NSUUID().uuidString
                expect(service.snippetKeyCombo(forIdentifier: identifier)).to(beNil())

                let keyCombo = KeyCombo(QWERTYKeyCode: 0, carbonModifiers: cmdKey)!
                service.registerSnippetHotKey(with: identifier, keyCombo: keyCombo)

                expect(service.snippetKeyCombo(forIdentifier: identifier)).toNot(beNil())
                expect(service.snippetKeyCombo(forIdentifier: identifier)) == keyCombo

                let changeKeyCombo = KeyCombo(doubledCarbonModifiers: shiftKey)!
                service.registerSnippetHotKey(with: identifier, keyCombo: changeKeyCombo)

                expect(service.snippetKeyCombo(forIdentifier: identifier)) != keyCombo
                expect(service.snippetKeyCombo(forIdentifier: identifier)) == changeKeyCombo

                service.unregisterSnippetHotKey(with: identifier)
                expect(service.snippetKeyCombo(forIdentifier: identifier)).to(beNil())
            }

            afterEach {
                let defaults = AppEnvironment.current.defaults
                defaults.removeObject(forKey: Constants.HotKey.folderKeyCombos)
                defaults.synchronize()
            }
        }
    }
}
