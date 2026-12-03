import Foundation
import DocumentXPC

enum DocumentRelayProvisioningParser {
    private struct Response: Decodable {
        let login_id: String?
        let token: Data?
        let tg_user_id: Int64?
        let account_token: String?
    }

    static func parse(_ data: Data) -> Data? {
        guard data.count <= DocumentRelayProvisioningReply.maximumBytes,
              let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let reply: DocumentRelayProvisioningReply
        switch (response.login_id, response.token, response.tg_user_id, response.account_token) {
        case let (id?, token?, nil, nil):
            reply = .challenge(id: id, token: token)
        case let (nil, nil, userID?, token?):
            reply = .grant(userID: userID, token: token)
        default:
            return nil
        }
        return reply.isValid ? DocumentWire.encode(reply) : nil
    }
}
