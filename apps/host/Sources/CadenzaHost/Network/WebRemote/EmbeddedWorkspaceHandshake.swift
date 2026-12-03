import Foundation

enum EmbeddedWorkspaceHandshake {
    enum FirstMessage: Equatable {
        case remote
        case embedded(token: String, clientVersion: String)
        case invalid
    }

    static func parse(_ data: Data) -> FirstMessage {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = object["type"] as? String
        else { return .remote }
        guard type == "embedded.auth" else { return .remote }
        let required = Set(["type", "version", "token", "client_version"])
        guard Set(object.keys) == required,
            object["version"] as? Int == 1,
            let token = object["token"] as? String,
            Data(base64Encoded: token)?.count == 32,
            let clientVersion = object["client_version"] as? String,
            (1...64).contains(clientVersion.count),
            !clientVersion.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return .invalid }
        return .embedded(token: token, clientVersion: clientVersion)
    }
}
