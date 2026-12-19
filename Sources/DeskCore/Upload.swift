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
        struct Metadata: Decodable {
            let handle, name, mime, sha256: String
            let size: Int
        }
        let row = try JSONDecoder().decode(Metadata.self, from: data)
        guard row.handle.utf8.count == 64,
              row.handle.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              row.name.utf8.elementsEqual(name.utf8), row.mime == mime, row.size == bytes.count,
              row.sha256 == SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
        else { throw ChatError.invalid }
        return row.handle
    }
}
