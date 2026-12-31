import Quick
import Nimble
import RealmSwift
@testable import Clipy

class VaultContentSpec: QuickSpec {
    override class func spec() {

        beforeEach {
            Realm.Configuration.defaultConfiguration.inMemoryIdentifier = NSUUID().uuidString
        }

        describe("Locked vault content") {
            var vaultID = ""

            beforeEach {
                let folder = CPYFolder()
                folder.title = "Vault"
                folder.isVault = true
                let snippet = CPYSnippet()
                snippet.title = "token"
                snippet.content = "zzz-vault-content"
                folder.snippets.append(snippet)
                let realm = try! Realm()
                realm.transaction { realm.add(folder) }
                vaultID = folder.identifier
                MainActor.assumeIsolated { VaultAuthService.shared.lockAll() }
            }

            it("is not expanded when the picker opens on the vault folder") {
                let expanded: Bool = MainActor.assumeIsolated {
                    let model = SnippetPickerViewModel()
                    model.load(filterFolderID: vaultID)
                    return model.expandedFolderIDs.contains(vaultID)
                }
                expect(expanded) == false
            }

            it("does not match the editor's sidebar filter") {
                let listed: Bool = MainActor.assumeIsolated {
                    let model = SnippetsEditorViewModel()
                    model.load()
                    model.sidebarFilter = "zzz-vault"
                    return model.filteredFolders.contains { $0.id == vaultID }
                }
                expect(listed) == false
            }

            it("is not expanded by installing a template into the vault folder") {
                let expanded: Bool = MainActor.assumeIsolated {
                    let model = SnippetsEditorViewModel()
                    model.load()
                    model.selectedFolderID = vaultID
                    model.installTemplate(SnippetTemplateLibrary.templates[0])
                    return model.expandedFolderIDs.contains(vaultID) || model.selectedSnippetID != nil
                }
                expect(expanded) == false
            }

            it("counts a lock and unlock in between as no longer unlocked") {
                let (before, after): (Bool, Bool) = MainActor.assumeIsolated {
                    let service = VaultAuthService.shared
                    let original = service.evaluate
                    defer { service.evaluate = original }
                    service.evaluate = { _, done in done(true) }
                    service.authenticate(folderID: vaultID) { _ in }
                    let generation = service.lockGeneration
                    let before = service.isStillUnlocked(vaultID, since: generation)
                    service.lockAll()
                    service.authenticate(folderID: vaultID) { _ in }
                    return (before, service.isStillUnlocked(vaultID, since: generation))
                }
                expect(before) == true
                expect(after) == false
            }

            it("cannot be pasted from a menu item while locked") {
                let realm = try! Realm()
                let snippet = realm.object(ofType: CPYFolder.self, forPrimaryKey: vaultID)!.snippets[0]
                let allowed = MainActor.assumeIsolated { VaultAuthService.shared.allows(snippet) }
                expect(allowed) == false
                expect(MainActor.assumeIsolated { VaultAuthService.shared.allows(CPYSnippet()) }) == true
            }
        }

        describe("Vault unlock per surface") {
            var original: ((String, @escaping (Bool) -> Void) -> Void)!

            beforeEach {
                MainActor.assumeIsolated {
                    original = VaultAuthService.shared.evaluate
                    VaultAuthService.shared.evaluate = { _, done in done(true) }
                    VaultAuthService.shared.lockAll()
                }
            }

            afterEach {
                MainActor.assumeIsolated {
                    VaultAuthService.shared.evaluate = original
                    VaultAuthService.shared.lockAll()
                }
            }

            it("locks every vault when the snippet picker closes") {
                let unlocked: Bool = MainActor.assumeIsolated {
                    VaultAuthService.shared.authenticate(folderID: "vault-3") { _ in }
                    SnippetPickerWindowController.shared.dismiss()
                    return VaultAuthService.shared.isUnlocked("vault-3")
                }
                expect(unlocked) == false
            }

            it("opens the snippet editor with every vault locked") {
                let unlocked: Bool = MainActor.assumeIsolated {
                    VaultAuthService.shared.authenticate(folderID: "vault-4") { _ in }
                    ModernSnippetsWindowController.shared.showWindow(nil)
                    defer { ModernSnippetsWindowController.shared.close() }
                    return VaultAuthService.shared.isUnlocked("vault-4")
                }
                expect(unlocked) == false
            }

            it("locks the vault as the picker closes and still pastes the vault script's output") {
                let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.clipy-app.Clipy.tests.\(UUID().uuidString)"))
                let pastesWithCommand = AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.inputPasteCommand)
                AppEnvironment.current.defaults.set(false, forKey: Constants.UserDefaults.inputPasteCommand)
                AppEnvironment.push(pasteService: PasteService(pasteboard: pasteboard))
                defer {
                    AppEnvironment.popLast()
                    pasteboard.releaseGlobally()
                    AppEnvironment.current.defaults.set(pastesWithCommand, forKey: Constants.UserDefaults.inputPasteCommand)
                }
                let folder = CPYFolder()
                folder.isVault = true
                let snippet = CPYSnippet()
                snippet.type = .script
                snippet.isEphemeral = false
                snippet.content = "printf vault-output"
                folder.snippets.append(snippet)
                let realm = try! Realm()
                realm.transaction { realm.add(folder) }

                let unlockedAfterClose: Bool = MainActor.assumeIsolated {
                    let model = SnippetPickerViewModel()
                    model.load()
                    VaultAuthService.shared.authenticate(folderID: folder.identifier) { _ in }
                    model.pasteSnippet(withID: snippet.identifier)
                    return VaultAuthService.shared.isUnlocked(folder.identifier)
                }
                expect(unlockedAfterClose) == false
                expect(pasteboard.string(forType: .string)).toEventually(equal("vault-output"), timeout: .seconds(5))
            }

            it("drops a vault script's output after a lock, and leaves a fresh unlock alone") {
                let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.clipy-app.Clipy.tests.\(UUID().uuidString)"))
                let pastesWithCommand = AppEnvironment.current.defaults.bool(forKey: Constants.UserDefaults.inputPasteCommand)
                AppEnvironment.current.defaults.set(false, forKey: Constants.UserDefaults.inputPasteCommand)
                AppEnvironment.push(pasteService: PasteService(pasteboard: pasteboard))
                defer {
                    AppEnvironment.popLast()
                    pasteboard.releaseGlobally()
                    AppEnvironment.current.defaults.set(pastesWithCommand, forKey: Constants.UserDefaults.inputPasteCommand)
                }
                let folder = CPYFolder()
                folder.isVault = true
                let snippet = CPYSnippet()
                snippet.type = .script
                snippet.isEphemeral = false
                snippet.content = "sleep 1; printf vault-output"
                folder.snippets.append(snippet)
                let realm = try! Realm()
                realm.transaction { realm.add(folder) }

                MainActor.assumeIsolated {
                    let model = SnippetPickerViewModel()
                    model.load()
                    VaultAuthService.shared.authenticate(folderID: folder.identifier) { _ in }
                    model.pasteSnippet(withID: snippet.identifier)
                    VaultAuthService.shared.lockAll()
                    VaultAuthService.shared.authenticate(folderID: folder.identifier) { _ in }
                }
                // The script sleeps 1 s; give its completion time to run before checking it did nothing
                RunLoop.main.run(until: Date().addingTimeInterval(2.5))
                expect(pasteboard.string(forType: .string)).to(beNil())
                expect(MainActor.assumeIsolated { VaultAuthService.shared.isUnlocked(folder.identifier) }) == true
            }
        }
    }
}
