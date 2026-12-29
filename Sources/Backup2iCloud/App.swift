import SwiftUI
import SyncEngine

@main
enum Main {
    @MainActor private static let delegate = AppDelegate()

    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--preview" { return preview(args[2]) }
        if args.contains(SoundPermission.argument) { return print(SoundPermission.system.check().rawValue, terminator: "") }
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }

    /// Preview in Terminal with the default rules. Writes nothing.
    private static func preview(_ path: String) {
        let folder = Folder(id: "preview", source: path, destinationName: "Mac Backup/" + (path as NSString).lastPathComponent)
        do {
            let p = try Syncer.plan(Model.job(folder, Config()))
            print("Included: \(p.totalFiles) files, \(bytes(p.totalBytes)); to copy \(p.copies.count), to delete \(p.deletedFileCount)")
            for t in p.topFolders.prefix(15) { print("  \(bytes(t.bytes))\t\(t.name)") }
            print("Excluded:")
            for (reason, items) in Dictionary(grouping: p.skipped, by: \.reason).sorted(by: { $0.value.count > $1.value.count }) {
                print("  \(items.count)\t\(reason)")
                if reason.hasPrefix("Docker") { items.forEach { print("\t\t\($0.path)") } }
            }
            for i in p.issues { print("Problem: \(i.path): \(i.message)") }
        } catch {
            print("Error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
