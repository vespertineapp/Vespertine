// STUB (failing-first run only)
import Foundation
import GRDB

public struct FolderTree: Sendable, Equatable {
    public struct Entry: Sendable, Hashable {
        public var directory: String
        public var albumKey: String
        public var tracks: Int
        public init(directory: String, albumKey: String, tracks: Int) {
            self.directory = directory; self.albumKey = albumKey; self.tracks = tracks
        }
    }
    public struct Node: Sendable, Equatable, Identifiable {
        public var id: String { path }
        public let path: String
        public let name: String
        public let depth: Int
        public internal(set) var children: [Int] = []
        public internal(set) var tracks = 0
        public internal(set) var albumKeys: [String] = []
    }
    public private(set) var nodes: [Node]
    public init(root: String, entries: some Sequence<Entry>) {
        nodes = [Node(path: root, name: root, depth: 0)]
    }
    public var root: Node { nodes[0] }
    public var count: Int { nodes.count }
    public func node(at path: String) -> Node? { nil }
    public func children(of path: String) -> [Node] { [] }
    public func parent(of path: String) -> String? { nil }
    public func ancestors(of path: String) -> [String] { [] }
    public func albumKeys(under path: String) -> Set<String> { [] }
    public static func trees(roots: [Int64: String], entries: [Int64: [Entry]]) -> [Int64: FolderTree] { [:] }
}

extension LibraryDatabase {
    public func folderEntries(_ db: Database) throws -> [Int64: [FolderTree.Entry]] { [:] }
}
