import Quick
import Nimble
@testable import Clipy

class EphemeralPasteSpec: QuickSpec {
    override class func spec() {

        describe("Ephemeral paste") {
            var pasteboard: NSPasteboard!
            var pastesWithCommand: Bool!

            beforeEach {
                let defaults = AppEnvironment.current.defaults
                pastesWithCommand = defaults.bool(forKey: Constants.UserDefaults.inputPasteCommand)
                defaults.set(false, forKey: Constants.UserDefaults.inputPasteCommand)
                defaults.set(0, forKey: Constants.UserDefaults.ephemeralAutoClearSeconds)
                pasteboard = NSPasteboard(name: NSPasteboard.Name("com.clipy-app.Clipy.tests.\(UUID().uuidString)"))
                AppEnvironment.push(pasteService: PasteService(pasteboard: pasteboard))
            }

            afterEach {
                AppEnvironment.popLast()
                pasteboard.releaseGlobally()
                AppEnvironment.current.defaults.set(pastesWithCommand, forKey: Constants.UserDefaults.inputPasteCommand)
            }

            it("marks the write itself, so the output never reaches history") {
                AppEnvironment.current.pasteService.pasteEphemeral(with: "script output: hunter2")
                expect(pasteboard.string(forType: .string)) == "script output: hunter2"
                expect(ClipService.snapshot(of: pasteboard).isPrivate) == true
            }

            it("leaves the next ordinary copy capturable") {
                AppEnvironment.current.pasteService.pasteEphemeral(with: "script output: hunter2")
                pasteboard.declareTypes([.string], owner: nil)
                pasteboard.setString("an ordinary copy", forType: .string)
                expect(ClipService.snapshot(of: pasteboard).isPrivate) == false
            }
        }
    }
}
