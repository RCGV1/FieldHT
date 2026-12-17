import SwiftUI

public enum RadioArtwork {
    static let resourceBundle: Bundle = {
        #if SWIFT_PACKAGE
        if let url = Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil)?
            .first(where: { $0.lastPathComponent.hasSuffix("_FieldHTAPRSUI.bundle") }),
           let packaged = Bundle(url: url) { return packaged }
        if Bundle.main.bundleURL.pathExtension != "app" { return .module }
        #endif
        return .main
    }()

    #if os(macOS)
    public static let handheld: Image = {
        guard let url = resourceBundle.url(forResource: "UVProOutline", withExtension: "svg"),
              let icon = NSImage(contentsOf: url) else {
            return Image(systemName: "antenna.radiowaves.left.and.right")
        }
        icon.isTemplate = true
        return Image(nsImage: icon).renderingMode(.template)
    }()
    #endif
}
