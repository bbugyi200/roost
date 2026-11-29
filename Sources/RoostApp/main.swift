import Foundation

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--render-gallery" {
    guard args.count >= 2 else {
        fputs("usage: Roost --render-gallery DIR\n", stderr)
        exit(2)
    }
    let directory = URL(fileURLWithPath: args[1], isDirectory: true)
    do {
        try MainActor.assumeIsolated { try GalleryRenderer.render(to: directory) }
    } catch {
        fputs("Roost: gallery render failed: \(error)\n", stderr)
        exit(1)
    }
} else {
    print("Roost: under construction")
}
