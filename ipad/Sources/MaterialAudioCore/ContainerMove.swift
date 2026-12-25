// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// iOS may give the app's data another place with every update and new
/// signature: `…/Containers/Data/Application/<UUID>/`. The files move along;
/// the paths written down in them do not.
struct ContainerMove {
    /// Where the data was before, told by the UUIDs.
    private(set) var former: Set<String> = []
    private let current: String
    private let marker: URL

    private static let parent = "Containers/Data/Application/"

    /// nil outside such a container. Brings the paths in the files of
    /// `directory` up to date; `finish()` once all else has followed.
    init?(directory: URL) {
        let path = directory.path
        guard let found = path.range(of: Self.parent) else { return nil }
        let rest = path[found.upperBound...]
        current = String(rest.prefix(36))
        guard UUID(uuidString: current) != nil, let inside = rest.dropFirst(37).split(separator: "/").first else { return nil }
        marker = directory.appendingPathComponent("container-id")
        let known = (try? String(contentsOf: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if known == current { return }

        let manager = FileManager.default
        let children = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let kept = (try? manager.contentsOfDirectory(at: directory.appendingPathComponent("Lyrics/kept"),
                                                     includingPropertiesForKeys: nil)) ?? []
        let files = (children + kept).filter { ["json", "jsonl"].contains($0.pathExtension) }
        if let known, UUID(uuidString: known) != nil {
            former = [known]
        } else {
            // Songs may lie in the folders of other apps too, which have such
            // a UUID of their own. Only this app's paths lead to its `inside`.
            for file in files {
                guard let data = try? Data(contentsOf: file) else { continue }
                former.formUnion(Self.owners(in: data, inside: String(inside)))
            }
            former.remove(current)
        }
        guard !former.isEmpty else { return }
        for file in files {
            guard var data = try? Data(contentsOf: file) else { continue }
            var changed = false
            for id in former {
                let old = Data(id.utf8), new = Data(current.utf8)
                var from = data.startIndex
                while let hit = data.range(of: old, in: from ..< data.endIndex) {
                    data.replaceSubrange(hit, with: new)
                    from = hit.upperBound
                    changed = true
                }
            }
            if changed { try? data.write(to: file, options: .atomic) }
        }
    }

    /// The same path as it was before the moves.
    func formerNames(of text: String) -> [String] {
        text.contains(current) ? former.map { text.replacingOccurrences(of: current, with: $0) } : []
    }

    func finish() {
        try? FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(current.utf8).write(to: marker, options: .atomic)
    }

    /// JSON may write a slash as `\/`.
    private static func owners(in data: Data, inside: String) -> Set<String> {
        var found: Set<String> = []
        for slash in ["/", "\\/"] {
            let start = Data(parent.replacingOccurrences(of: "/", with: slash).utf8)
            let end = Data((slash + inside + slash).utf8)
            var from = data.startIndex
            while let hit = data.range(of: start, in: from ..< data.endIndex) {
                from = hit.upperBound
                guard data.endIndex - from >= 36 + end.count else { break }
                let id = String(decoding: data[from ..< from + 36], as: UTF8.self)
                if data[(from + 36)...].starts(with: end), UUID(uuidString: id) != nil { found.insert(id) }
            }
        }
        return found
    }
}
