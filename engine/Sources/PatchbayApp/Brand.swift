import AppKit
import SwiftUI

/// Butea Studio's colours and marks.
enum Brand {
    static let flame = Color(red: 1, green: 0.353, blue: 0.02)
    static let charcoal = Color(red: 0.125, green: 0.141, blue: 0.149)
    static let paper = Color(red: 0.953, green: 0.941, blue: 0.918)

    /// Missing when the app runs outside its bundle (tests, `swift run`).
    static let menuBarIcon: NSImage? = {
        let image = NSImage(named: "menubarTemplate")
        image?.isTemplate = true
        return image
    }()

    static let mascot = Bundle.main.url(forResource: "oops", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
}

/// The studio's endorsement mark. The mascot always sits on warm paper, also in dark mode.
struct CraftedByButea: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            if let mascot = Brand.mascot {
                Image(nsImage: mascot).resizable().scaledToFit()
                    .padding(2)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Brand.paper))
            }
            Text("Crafted by Butea")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(scheme == .dark ? Brand.paper : Brand.charcoal)
        }
        .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 3)
        .background(Capsule().fill(scheme == .dark ? Brand.charcoal : Brand.paper))
        .overlay(Capsule().stroke(Color.primary.opacity(0.12)))
        .fixedSize()
    }
}
