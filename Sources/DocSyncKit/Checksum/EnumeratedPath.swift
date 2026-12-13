import Foundation

enum EnumeratedPath {
    /// Returns the last `level` components of `url`'s path, i.e. the entry's path relative to the
    /// root the enumerator was created for.
    ///
    /// A URL-based enumerator reports absolute URLs that may start with a different spelling of the
    /// root than the one passed in (`/var` becomes `/private/var`), so the relative path is read off
    /// the end of the path using the enumerator's depth instead of by stripping a prefix. Directory URLs
    /// carry a trailing slash, which is ignored.
    static func relativePath(of url: URL, level: Int) -> String {
        var path = url.path(percentEncoded: false)
        if path.utf8.last == UInt8(ascii: "/") {
            path.removeLast()
        }
        let utf8 = path.utf8
        var index = utf8.endIndex
        var slashes = 0
        while index > utf8.startIndex {
            let previous = utf8.index(before: index)
            if utf8[previous] == UInt8(ascii: "/") {
                slashes += 1
                if slashes == level {
                    return String(path[index...])
                }
            }
            index = previous
        }
        return path
    }
}
