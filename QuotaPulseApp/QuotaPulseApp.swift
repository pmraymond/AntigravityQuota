import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme == "quotapulse" {
                Task { @MainActor in
                    QuotaFetcher.shared.refresh()
                }
            }
        }
    }
}

@main
struct QuotaPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var fetcher = QuotaFetcher.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(fetcher: fetcher)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                if let title = fetcher.menuBarTitle {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
