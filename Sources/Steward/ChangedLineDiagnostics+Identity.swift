import Foundation

extension ChangedLineDiagnostics {
    /// The device and the file number of the entry at `path` itself, a link
    /// not followed, or nil when there's none.
    static func identity(at path: String) -> [Int]? {
        Blocking.withAutoreleasePool {
            guard
                let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                let device = (attributes[.systemNumber] as? NSNumber)?.intValue,
                let file = (attributes[.systemFileNumber] as? NSNumber)?.intValue
            else { return nil }
            return [device, file]
        }
    }
}
