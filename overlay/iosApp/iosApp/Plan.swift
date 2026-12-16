import ComposeApp
import Foundation
import UIKit
import CryptoKit
import Network
import SafariServices
import Security

private extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(url64: String) {
        let v = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: v + String(repeating: "=", count: (4 - v.count % 4) % 4))
    }
}

private struct Session: Codable {
    let client: String
    let subject: String
    let access: String
    let refresh: String
    let expiry: Date
    let model: String
    let name: String
}

private enum PlanError: Error { case invalid, unauthorized, expired, limit, storage }
private typealias Object = [String:Any]

private func object(_ bytes: Data) throws -> Object {
    guard let result = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw PlanError.invalid }
    return result
}

private func encoded(_ dict: [String:String]) -> String {
    var c = URLComponents()
    c.queryItems = dict.map { URLQueryItem(name: $0.key, value: $0.value) }
    return (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
}

private func form(_ route: String, _ body: [String:String]) -> URLRequest {
    var req = URLRequest(url: URL(string: "https://auth.openai.com/api/accounts/oauth/" + route)!)
    req.httpMethod = "POST"
    req.httpBody = Data(encoded(body).utf8)
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    return req
}

private func check(_ response: URLResponse) throws {
    switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
    case 200...299: return
    case 401, 403: throw PlanError.unauthorized
    case 429: throw PlanError.limit
    default: throw PlanError.invalid
    }
}

private func json(_ request: URLRequest) async throws -> Object {
    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
    try check(response)
    return try object(data)
}

// DER RSAPublicKey (PKCS #1) from the issuer's RSA modulus and exponent.
private func der(_ type: UInt8, _ body: Data) -> Data {
    let n = body.count
    let length: [UInt8] = n < 128 ? [UInt8(n)] : n < 256 ? [129,UInt8(n)] : [130,UInt8(n >> 8),UInt8(n & 255)]
    return Data([type] + length) + body
}

private func verify(_ jwt: String, client: String, nonce: String) async throws -> String {
    let parts = jwt.components(separatedBy: ".")
    guard parts.count == 3, let h = Data(url64: parts[0]), let b = Data(url64: parts[1]),
          let signature = Data(url64: parts[2]) else { throw PlanError.invalid }
    let header = try object(h)
    guard header["alg"] as? String == "RS256", let kid = header["kid"] as? String else { throw PlanError.invalid }
    let keys = try await json(URLRequest(url: URL(string: "https://auth.openai.com/.well-known/jwks.json")!))
    guard let key = (keys["keys"] as? [Object])?.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
          let n = Data(url64: key["n"] as? String ?? ""), (256...1024).contains(n.count),
          let e = Data(url64: key["e"] as? String ?? ""), (1...8).contains(e.count) else { throw PlanError.invalid }
    func integer(_ d: Data) -> Data { der(2, d[d.startIndex] >= 128 ? Data([0]) + d : d) }
    let bytes = der(48, integer(n) + integer(e))
    let attrs = [kSecAttrKeyType as String:kSecAttrKeyTypeRSA, kSecAttrKeyClass as String:kSecAttrKeyClassPublic] as CFDictionary
    guard let pub = SecKeyCreateWithData(bytes as CFData, attrs, nil),
          SecKeyVerifySignature(pub, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0]+"."+parts[1]).utf8) as CFData, signature as CFData, nil) else { throw PlanError.invalid }
    let claims = try object(b)
    let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
    guard claims["iss"] as? String == "https://auth.openai.com", audiences.contains(client),
          audiences.count == 1 || claims["azp"] as? String == client,
          claims["nonce"] as? String == nonce, (claims["exp"] as? Double ?? 0) > Date().timeIntervalSince1970,
          let subject = claims["sub"] as? String, !subject.isEmpty else { throw PlanError.invalid }
    return subject
}

final class Plan: NSObject, ChatPlanBridge, SFSafariViewControllerDelegate {
    static let shared = Plan()
    private let resource = "https://api.openai.com/v1"
    private var listener: NWListener?
    private weak var browser: SFSafariViewController?
    private var session: Session?
    private var busy = false
    private var attempt = UUID()
    private let account = [kSecClass as String:kSecClassGenericPassword as String,
                           kSecAttrService as String:"ru.mesh.expressive.chatplan",
                           kSecAttrAccount as String:"active"]

    private func status(_ text: String) {
        PlanLoginKt.updateChatPlan(model: session?.name ?? "", message: text)
    }
    func restore() {
        var query: Object = account
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let d = item as? Data {
            session = try? JSONDecoder().decode(Session.self, from: d)
        }
        status(session == nil ? "" : "Подключён ChatGPT")
    }
    private func save(_ value: Session) throws {
        var query: Object = account
        let data = try JSONEncoder().encode(value)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var result = SecItemAdd(query as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(account as CFDictionary,[kSecValueData:data] as CFDictionary)
        }
        guard result == errSecSuccess else { throw PlanError.storage }
        session = value
        status("Подключён ChatGPT")
    }
    private func close() {
        listener?.cancel()
        listener = nil
        browser?.dismiss(animated: true)
        browser = nil
    }
    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        if controller === browser { close(); status("Вход отменён") }
    }
    func connect() {
        guard listener == nil && !busy else { return }
        let defaults = UserDefaults.standard
        let host = defaults.string(forKey: "plan.host") ?? "urn:uuid:" + UUID().uuidString.lowercased()
        defaults.set(host, forKey: "plan.host")
        let verifier = UUID().uuidString + UUID().uuidString
        let state = UUID().uuidString, nonce = UUID().uuidString
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: params) else { status("Не удалось открыть обратный адрес"); return }
        self.listener = listener
        let id = UUID()
        attempt = id
        var redirect = ""
        status("Ожидаем вход в браузере…")
        listener.stateUpdateHandler = { [weak self, weak listener] value in
            guard let self, let listener, self.listener === listener else { return }
            if case .failed = value { self.close(); self.status("Не удалось начать вход"); return }
            guard case .ready = value, let port = listener.port else { return }
            redirect = "http://127.0.0.1:\(port.rawValue)/auth/callback"
            let query = encoded(["client_id":"dynamic_agent_client","agent_name_hint":"Meshly",
                "ext_agent_host_id":host,"response_type":"code","redirect_uri":redirect,
                "scope":"openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                "resource":self.resource,"state":state,"nonce":nonce,"code_challenge_method":"S256",
                "code_challenge":Data(SHA256.hash(data: Data(verifier.utf8))).url64])
            guard let url = URL(string:"https://auth.openai.com/api/accounts/authorize?" + query),
                  var presenter = UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene})
                    .flatMap({$0.windows}).first(where: {$0.isKeyWindow})?.rootViewController else {
                self.close(); self.status("Не удалось открыть браузер"); return
            }
            while let next = presenter.presentedViewController { presenter = next }
            let safari = SFSafariViewController(url: url)
            safari.delegate = self
            self.browser = safari
            presenter.present(safari, animated: true)
        }
        listener.newConnectionHandler = { [weak self, weak listener] conn in
            conn.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now()+5) { conn.cancel() }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                guard let self, let listener, self.listener === listener, let data,
                      let line = String(data:data,encoding:.utf8)?.components(separatedBy:"\r\n").first,
                      line.hasPrefix("GET /auth/callback?"),
                      let url = URLComponents(string:String(line.split(separator:" ")[1])) else { conn.cancel(); return }
                func field(_ key: String) -> String? { url.queryItems?.first(where: {$0.name == key})?.value }
                guard field("state") == state else { conn.cancel(); return }
                conn.send(content:Data("HTTP/1.1 200 OK\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: 2\r\n\r\nOK".utf8),completion:.contentProcessed { _ in conn.cancel() })
                self.close()
                guard field("error") == nil, let code = field("code"), let client = field("client_id"),
                      !client.isEmpty, client != "dynamic_agent_client" else { self.status("Вход отклонён"); return }
                self.busy = true
                Task { @MainActor in
                    defer { self.busy = false }
                    do {
                        let tokens = try await json(form("token",["grant_type":"authorization_code","client_id":client,
                            "code":code,"code_verifier":verifier,"redirect_uri":redirect,"resource":self.resource]))
                        guard let jwt = tokens["id_token"] as? String, let access = tokens["access_token"] as? String,
                              let refresh = tokens["refresh_token"] as? String, let ttl = tokens["expires_in"] as? Double,
                              (tokens["scope"] as? String)?.split(separator:" ").contains("chatgpt.tokens.use.direct") == true
                        else { throw PlanError.unauthorized }
                        let sub = try await verify(jwt,client:client,nonce:nonce)
                        var request = URLRequest(url:URL(string:self.resource+"/models")!)
                        request.setValue("Bearer "+access,forHTTPHeaderField:"Authorization")
                        let models = try await json(request)
                        guard let model = (models["models"] as? [Object])?.first(where: { $0["visibility"] as? String == "list" }),
                              let slug = model["slug"] as? String, self.attempt == id else { throw PlanError.invalid }
                        try self.save(Session(client:client,subject:sub,access:access,refresh:refresh,
                            expiry:Date().addingTimeInterval(ttl),model:slug,name:model["display_name"] as? String ?? slug))
                    } catch { self.status("Вход не завершён. Проверь доступ к тарифу и разрешения ChatGPT.") }
                }
            }
        }
        listener.start(queue:.main)
        DispatchQueue.main.asyncAfter(deadline: .now()+300) { [weak self] in
            if self?.attempt == id && self?.listener != nil { self?.close(); self?.status("Время входа истекло") }
        }
    }

    func disconnect() {
        let old = session
        attempt = UUID()
        close()
        session = nil
        let result = SecItemDelete(account as CFDictionary)
        status(result == errSecSuccess || result == errSecItemNotFound ? "ChatGPT отключён" : "Проверь доступ в настройках ChatGPT")
        guard let old else { return }
        Task { @MainActor in
            do {
                let (_, response) = try await URLSession(configuration: .ephemeral).data(for: form("revoke", [
                    "client_id":old.client, "token_type_hint":"refresh_token", "token":old.refresh]))
                try check(response)
            } catch {
                if self.session == nil { self.status("Вход удалён на устройстве. Проверь отзыв доступа в ChatGPT.") }
            }
        }
    }

    private func liveSession() async throws -> Session {
        guard let old = session else { throw PlanError.expired }
        if old.expiry.timeIntervalSinceNow > 90 { return old }
        let data = try await json(form("token",["grant_type":"refresh_token","client_id":old.client,
            "refresh_token":old.refresh,"resource":resource]))
        guard session?.client == old.client, let key = data["access_token"] as? String,
              let seconds = data["expires_in"] as? Double else { throw PlanError.expired }
        if let scope = data["scope"] as? String, !scope.split(separator:" ").contains("chatgpt.tokens.use.direct") {
            throw PlanError.unauthorized
        }
        let updated = Session(client:old.client,subject:old.subject,access:key,
            refresh:data["refresh_token"] as? String ?? old.refresh,expiry:Date().addingTimeInterval(seconds),
            model:old.model,name:old.name)
        try save(updated)
        return updated
    }

    func answer(prompt: String, reply: ChatReply) {
        guard !busy else { reply.finish(answer: "", error: "Дождись предыдущего запроса"); return }
        busy = true
        Task { @MainActor in
            defer { self.busy = false }
            do {
                let user = try await self.liveSession()
                var request = URLRequest(url:URL(string:self.resource+"/responses")!)
                request.timeoutInterval = 180
                request.httpMethod = "POST"
                request.setValue("Bearer "+user.access,forHTTPHeaderField:"Authorization")
                request.setValue("application/json",forHTTPHeaderField:"Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject:[
                    "model":user.model,"store":false,"stream":true,
                    "input":[["role":"user","content":prompt]]] as Object)
                let (stream,response) = try await URLSession(configuration:.ephemeral).bytes(for:request)
                try check(response)
                var output = ""
                for try await line in stream.lines {
                    guard session?.client == user.client else { throw PlanError.expired }
                    guard line.hasPrefix("data:"), let event = try? object(Data(line.dropFirst(5).utf8)) else { continue }
                    switch event["type"] as? String {
                    case "response.output_text.delta": output += event["delta"] as? String ?? ""
                    case "response.completed":
                        guard !output.isEmpty else { throw PlanError.invalid }
                        reply.finish(answer: output, error: ""); return
                    case "response.failed", "response.incomplete", "error": throw PlanError.invalid
                    default: break
                    }
                }
                throw PlanError.invalid
            } catch PlanError.limit { reply.finish(answer: "", error: "Достигнут лимит ChatGPT") }
            catch { reply.finish(answer: "", error: "Запрос ChatGPT не завершён. Проверь соединение или войди заново.") }
        }
    }
}
