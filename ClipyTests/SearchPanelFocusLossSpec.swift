import Quick
import Nimble
import RealmSwift
@testable import Clipy

class SearchPanelFocusLossSpec: QuickSpec {
    override class func spec() {

        let controller = ClipSearchWindowController.shared

        beforeEach {
            controller.show()
        }

        afterEach {
            controller.dismiss()
        }

        describe("ClipSearchWindowController.dismissOnFocusLoss") {
            it("closes the panel when the setting is on") {
                controller.dismissOnFocusLoss(enabled: true)
                expect(controller.window?.isVisible) == false
            }

            it("leaves the panel open when the setting is off") {
                controller.dismissOnFocusLoss(enabled: false)
                expect(controller.window?.isVisible) == true
            }
        }

        describe("the clip text the panel showed") {
            func render() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

            func clip(titled title: String) -> ClipItemViewModel {
                ClipItemViewModel(id: "1", title: title, fullText: "secret", primaryType: NSPasteboard.PasteboardType.string.rawValue,
                                  updateTime: Date(), isPinned: false, isColorCode: false, thumbnailKey: "", dataHash: "1")
            }

            let waysOut: [(String, () -> Void)] = [
                ("dismissing it", { controller.dismiss() }),
                ("losing focus", { controller.dismissOnFocusLoss(enabled: true) }),
                ("pasting", { controller.dismissAndPaste() }),
                ("closing its window", { controller.window?.close() }),
                ("opening it again", { controller.show() })
            ]
            for (name, leave) in waysOut {
                it("is freed by \(name)") {
                    weak var title: NSString?
                    var model: ClipSearchViewModel?
                    render()
                    autoreleasepool {
                        // Long enough that Swift keeps this very object instead of copying it
                        let tracked = NSString(format: "a secret clip title, %@", UUID().uuidString)
                        title = tracked
                        model = controller.viewModel
                        MainActor.assumeIsolated {
                            model?.clips = [clip(titled: tracked as String)]
                            model?.ocrText = "secret"
                        }
                    }
                    autoreleasepool { render() }
                    expect(title).toNot(beNil())

                    MainActor.assumeIsolated { model?.searchText = "secret" }
                    autoreleasepool { leave() }
                    expect(title).to(beNil())
                    MainActor.assumeIsolated {
                        expect(model?.clips).to(beEmpty())
                        expect(model?.ocrText).to(beNil())
                        expect(model?.searchText) == ""
                    }
                }
            }

            it("does not come back with text recognition that finishes after the panel closed") {
                MainActor.assumeIsolated {
                    let model = controller.viewModel
                    model?.finishOCR(with: "on time")
                    expect(model?.ocrText) == "on time"
                    controller.dismiss()
                    model?.finishOCR(with: "too late")
                    expect(model?.ocrText).to(beNil())
                }
            }

            it("does not come back with a reload after the panel closed") {
                Realm.Configuration.defaultConfiguration.inMemoryIdentifier = NSUUID().uuidString
                let realm = Realm.safeInstance()
                let saved = CPYClip()
                saved.dataHash = "1"
                saved.title = "secret"
                realm?.transaction { realm?.add(saved, update: .all) }
                MainActor.assumeIsolated {
                    let model = controller.viewModel
                    model?.loadClips()
                    expect(model?.clips.map(\.title)) == ["secret"]
                    controller.dismiss()
                    model?.reset()
                    expect(model?.clips).to(beEmpty())
                }
            }
        }
    }
}
