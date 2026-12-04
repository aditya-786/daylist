import AppKit
import DaylistCore
import SwiftUI
import XCTest
@testable import Daylist

@MainActor
final class AppearanceTests: XCTestCase {
    func testEveryConfigurableSourceHasASystemSymbol() {
        for source in TaskSource.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: source.symbol, accessibilityDescription: nil), source.title)
        }
    }

    func testDarkModeChangesBothOpenSurfacesAndReturnsToLight() async throws {
        _ = NSApplication.shared
        let store = AppStore(arguments: ["--preview"])
        let main = NSHostingView(rootView: MainView().environmentObject(store))
        let menu = NSHostingView(rootView: MenuPanel().environmentObject(store))
        let surfaces: [(NSView, NSSize)] = [(main, .init(width: 900, height: 680)), (menu, .init(width: 420, height: 600))]
        let windows = surfaces.map { view, size in
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.contentView = view
            return window
        }
        defer { for window in windows { window.contentView = nil } }

        for dark in [false, true, false] {
            store.setDarkMode(dark)
            try await Task.sleep(for: .milliseconds(40))
            for (view, _) in surfaces {
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                // The leading inset is sidebar chrome in the window and canvas in the panel.
                let pixel = try XCTUnwrap(rep.colorAt(x: 6, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(pixel.alphaComponent, 0.95)
                if dark { XCTAssertLessThan(pixel.redComponent, 0.25) }
                else { XCTAssertGreaterThan(pixel.redComponent, 0.85) }
            }
        }
    }
}
