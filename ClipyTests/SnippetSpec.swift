import Quick
import Nimble
import RealmSwift
@testable import Clipy

class SnippetSpec: QuickSpec {
    override class func spec() {

        beforeEach {
            Realm.Configuration.defaultConfiguration.inMemoryIdentifier = NSUUID().uuidString
        }

        describe("Epoch to Date template") {
            func run(clipboard: String, in dir: URL) -> String {
                let template = SnippetTemplateLibrary.templates.first { $0.name == "Epoch to Date" }!
                let process = Process()
                process.executableURL = URL(fileURLWithPath: template.shell)
                process.arguments = ["-c", template.content]
                process.currentDirectoryURL = dir
                process.environment = ["PATH": "/usr/bin:/bin", "CLIPBOARD": clipboard, "TZ": "UTC"]
                let pipe = Pipe()
                process.standardOutput = pipe
                try! process.run()
                process.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                return String(data: data, encoding: .utf8)!.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            it("treats clipboard text as data, never as a shell expression") {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }

                let output = run(clipboard: "a[$(touch marker)]", in: dir)

                expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("marker").path)) == false
                expect(output) == "[Invalid timestamp]"
                expect(run(clipboard: "17000 00000", in: dir)) == "[Invalid timestamp]"
            }

            it("still converts second and millisecond timestamps") {
                let dir = FileManager.default.temporaryDirectory
                expect(run(clipboard: "1700000000", in: dir)) == "2023-11-14 22:13:20 UTC"
                expect(run(clipboard: "1700000000000", in: dir)) == "2023-11-14 22:13:20 UTC"
                expect(run(clipboard: " 1700000000\n", in: dir)) == "2023-11-14 22:13:20 UTC"
            }
        }

        describe("Installed templates with a retired body") {
            func installed(_ content: String) -> CPYSnippet {
                let folder = CPYFolder()
                let snippet = CPYSnippet()
                snippet.type = .script
                snippet.content = content
                folder.snippets.append(snippet)
                let realm = try! Realm()
                realm.transaction { realm.add(folder) }
                return snippet
            }
            let retired = SnippetTemplateLibrary.retiredBodies.first { $0.value == "Epoch to Date" }!.key
            let current = SnippetTemplateLibrary.templates.first { $0.name == "Epoch to Date" }!.content

            it("gives an Epoch to Date snippet installed with the old body the current one") {
                let snippet = installed(retired)
                expect(try! SnippetTemplateLibrary.upgradeRetiredBodies(in: try! Realm())) == 1
                expect(snippet.content) == current
            }

            it("leaves an edited copy and an unrelated snippet alone") {
                let edited = installed(retired + "\n# mine")
                let other = installed("echo hello")
                expect(try! SnippetTemplateLibrary.upgradeRetiredBodies(in: try! Realm())) == 0
                expect(edited.content) == retired + "\n# mine"
                expect(other.content) == "echo hello"
            }

            it("leaves a snippet alone that became plain text after the first look") {
                let snippet = installed(retired)
                SnippetTemplateLibrary.upgradeWriteHook = {
                    let realm = try! Realm()
                    realm.transaction { snippet.type = .plainText }
                }
                defer { SnippetTemplateLibrary.upgradeWriteHook = nil }
                expect(try! SnippetTemplateLibrary.upgradeRetiredBodies(in: try! Realm())) == 0
                expect(snippet.content) == retired
            }

            it("refuses to run a retired body that is still installed") {
                var result: ScriptExecutionService.Result?
                ScriptExecutionService.execute(script: retired) { result = $0 }
                expect(result).toEventuallyNot(beNil(), timeout: .seconds(5))
                expect(result?.exitCode) == -1
                expect(result?.output) == ""
                expect(result?.error).to(contain("Epoch to Date"))
                expect(result?.error).to(contain("replace this script with the current"))
            }

            it("gives an imported Epoch to Date snippet the current body, so it runs without a relaunch") {
                func escaped(_ text: String) -> String {
                    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                        .replacingOccurrences(of: ">", with: "&gt;")
                }
                let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><folders><folder><title>Old</title><snippets>"
                    + "<snippet><title>Epoch to Date</title><content>\(escaped(retired))</content><type>1</type></snippet>"
                    + "<snippet><title>Mine</title><content>printf mine</content><type>1</type></snippet>"
                    + "</snippets></folder></folders>"
                let realm = try! Realm()
                try! SnippetsEditorViewModel.importSnippets(from: Data(xml.utf8), into: realm)
                let imported = realm.objects(CPYSnippet.self).filter("title == %@", "Epoch to Date").first
                expect(imported?.content) == current
                expect(realm.objects(CPYSnippet.self).filter("title == %@", "Mine").first?.content) == "printf mine"

                let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.clipy-app.Clipy.tests.\(UUID().uuidString)"))
                AppEnvironment.push(pasteService: PasteService(pasteboard: pasteboard))
                defer {
                    AppEnvironment.popLast()
                    pasteboard.releaseGlobally()
                }
                pasteboard.declareTypes([.string], owner: nil)
                pasteboard.setString("0", forType: .string)
                var result: ScriptExecutionService.Result?
                ScriptExecutionService.execute(script: imported?.content ?? "", environment: ["TZ": "UTC"]) { result = $0 }
                expect(result).toEventuallyNot(beNil(), timeout: .seconds(5))
                expect(result?.exitCode) == 0
                expect(result?.output.trimmingCharacters(in: .whitespacesAndNewlines)) == "1970-01-01 00:00:00 UTC"
            }

            it("records the body the Epoch to Date template shipped with before the fix") {
                expect(retired).to(contain("TIMESTAMP=$((TIMESTAMP / 1000))"))
                expect(retired).toNot(equal(current))
            }
        }

        describe("Sync database") {

            it("Merge snippet") {
                let snippet = CPYSnippet()
                let realm = try! Realm()
                realm.transaction { realm.add(snippet) }

                let snippet2 = CPYSnippet()
                snippet2.identifier = snippet.identifier
                snippet2.index = 100
                snippet2.title = "title"
                snippet2.content = "content"
                snippet2.merge()
                expect(snippet2.realm).to(beNil())

                expect(snippet.index) == snippet2.index
                expect(snippet.title) == snippet2.title
                expect(snippet.content) == snippet2.content
            }

            it("Remove snippet") {
                let realm = try! Realm()
                expect(realm.objects(CPYSnippet.self).count) == 0

                let snippet = CPYSnippet()
                realm.transaction { realm.add(snippet) }

                expect(realm.objects(CPYSnippet.self).count) == 1

                let snippet2 = CPYSnippet()
                snippet2.identifier = snippet.identifier
                snippet2.remove()

                expect(realm.objects(CPYSnippet.self).count) == 0
            }

            afterEach {
                let realm = try! Realm()
                realm.transaction { realm.deleteAll() }
            }

        }

    }
}
