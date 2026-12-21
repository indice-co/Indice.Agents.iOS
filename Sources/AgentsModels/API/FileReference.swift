import Foundation

/// Metadata of an attached file. The content type here describes the file itself.
public struct FileReference: APIModel, Hashable, Identifiable {
    public var id: UUID
    public var fileName: String
    public var contentType: String
    public var length: Int64
    public var sha256: String

    public init(id: UUID, fileName: String, contentType: String, length: Int64, sha256: String) {
        self.id = id
        self.fileName = fileName
        self.contentType = contentType
        self.length = length
        self.sha256 = sha256
    }
}
