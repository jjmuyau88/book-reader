#if canImport(BookReaderCore)
import BookReaderCore
#endif
import SwiftUI

#if os(macOS)
import AppKit

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure the window activates cleanly even when launched via `swift run`.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
#endif

@main
struct BookReaderApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    #endif

    @StateObject private var libraryStore = LibraryStore()
    @StateObject private var speechController = SpeechController()

    var body: some Scene {
        WindowGroup {
            BookReaderRootView(
                libraryStore: libraryStore,
                speechController: speechController
            )
            #if os(macOS)
            .frame(minWidth: 820, minHeight: 580)
            #endif
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Upload PDF…") {
                    NotificationCenter.default.post(name: .bookReaderImportPDFRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Button("Zoom In") {
                    NotificationCenter.default.post(name: .bookReaderZoomInRequested, object: nil)
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(libraryStore.selectedBook == nil)

                Button("Zoom Out") {
                    NotificationCenter.default.post(name: .bookReaderZoomOutRequested, object: nil)
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(libraryStore.selectedBook == nil)

                Button("Zoom to Fit") {
                    NotificationCenter.default.post(name: .bookReaderZoomFitRequested, object: nil)
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(libraryStore.selectedBook == nil)

                Divider()
            }

            CommandMenu("Read Aloud") {
                Button(speechController.isPlaying ? "Pause Reading Aloud" : "Play Reading Aloud") {
                    let page = libraryStore.selectedBook?.lastPageIndex ?? 0
                    speechController.togglePlayPause(currentPageIndex: page)
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(libraryStore.selectedBook == nil)

                Button("Stop Reading Aloud") {
                    speechController.stop()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!speechController.isActive)

                Divider()

                Button("Slower (-0.1x)") {
                    speechController.setRateMultiplier(speechController.rateMultiplier - 0.1)
                }
                .keyboardShortcut("[", modifiers: .command)

                Button("Faster (+0.1x)") {
                    speechController.setRateMultiplier(speechController.rateMultiplier + 0.1)
                }
                .keyboardShortcut("]", modifiers: .command)

                Button("Reset Speed (1.0x)") {
                    speechController.setRateMultiplier(SpeechRateMapper.defaultMultiplier)
                }
                .keyboardShortcut("\\", modifiers: .command)
            }
        }
    }
}
