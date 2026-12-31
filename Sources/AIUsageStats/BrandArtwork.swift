import AppKit

@MainActor
enum BrandArtwork {
    private static let bundledMascot = Bundle.appResources
        .url(forResource: "plush-mascot", withExtension: "png", subdirectory: "Character")
        .flatMap(NSImage.init(contentsOf:))

    static var mascot: NSImage? { bundledMascot ?? NSApp.applicationIconImage }
}
