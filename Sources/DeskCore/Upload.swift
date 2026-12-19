import CryptoKit
import Foundation

extension DraftFile {
    func upload(_ request: URLRequest, auth: Data, origin: String, id: UUID) throws -> URLRequest {
        struct Auth: Decodable { let nonce, token: String }
        let credentials = try JSONDecoder().decode(Auth.self, from: auth)
        guard [credentials.nonce, credentials.token].allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) }
        }) else { throw ChatError.invalid }
        var post = request
        post.httpMethod = "POST"
        post.httpBody = bytes
        post.setValue(origin, forHTTPHeaderField: "Origin")
        post.setValue(mime, forHTTPHeaderField: "Content-Type")
        post.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
        post.setValue(credentials.nonce, forHTTPHeaderField: "X-Desk-Nonce")
        post.setValue(credentials.token, forHTTPHeaderField: "X-Desk-Token")
        post.setValue(id.uuidString, forHTTPHeaderField: "X-Desk-Upload-ID")
        let encoded = Data(name.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        post.setValue(encoded, forHTTPHeaderField: "X-Desk-Name")
        return post
    }

    func verifiedHandle(_ data: Data) throws -> String {
        let row = try JSONDecoder().decode(Media.self, from: data)
        guard row.valid, row.matches(self) else { throw ChatError.invalid }
        return row.handle
    }
}

public struct Media: Decodable, Hashable, Sendable {
    let handle, sha256: String
    public let name, mime: String
    public let size: Int

    var valid: Bool {
        [handle, sha256].allSatisfy { value in
            value.utf8.count == 64 &&
                value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        } && (1...DraftFile.limit).contains(size) && DraftFile.safe(name)
    }

    func matches(_ file: DraftFile) -> Bool {
        name.utf8.elementsEqual(file.name.utf8) && mime == file.mime && size == file.bytes.count &&
            sha256 == SHA256.hash(data: file.bytes).map { String(format: "%02x", $0) }.joined()
    }
}

struct MediaList: Decodable, Equatable {
    let item: Media?
    let unavailable: Bool
    init(from decoder: Decoder) throws {
        let rows = try? [Media](from: decoder)
        item = rows?.count == 1 && rows?.first?.valid == true ? rows?.first : nil
        unavailable = item == nil && rows?.isEmpty != true
    }
}
