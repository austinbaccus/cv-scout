import CVScoutCore
import Foundation
import MCP
import NIOCore
import NIOHTTP1
import NIOPosix

/// Set on requests from the computer that the server runs on, and removed from any other.
let sameComputerHeader = "CV-Scout-Same-Computer"

/// The small web server in front of the MCP server. It also gives out resumes, for agents that upload them with a browser.
final class WebServer: Sendable {
    private let threads: MultiThreadedEventLoopGroup
    let port: Int

    init(store: Store, transport: StatelessHTTPServerTransport, guard: RequestGuard, address: String, port: Int) async throws {
        threads = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let router = Router(store: store, transport: transport, guard: `guard`)
        do {
            let channel = try await ServerBootstrap(group: threads)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                        try channel.pipeline.syncOperations.addHandler(Connection(router))
                    }
                }
                .bind(host: address, port: port).get()
            self.port = channel.localAddress?.port ?? port
        } catch {
            try? await threads.shutdownGracefully()
            throw error
        }
    }

    /// Closes every connection.
    func stop() async { try? await threads.shutdownGracefully() }
}

/// Keeps other websites out. There is no password, so a page in the user's browser must not be able to reach this server.
struct RequestGuard {
    var allowedHosts: Set<String> = []

    /// Why a request isn't allowed, or nil.
    func problem(method: String, host: String, origin: String?) -> String? {
        if !allows(host: host) { return "This address isn't allowed. Add it to the allowed names in CV Scout's settings to use it." }
        if let origin, !["GET", "HEAD"].contains(method), Self.address(origin) != host.lowercased() {
            return "Requests from other websites aren't allowed."
        }
        return nil
    }

    /// Whether a Host header is one that this Mac or a home network would use. A web page elsewhere could point its own domain at this address.
    func allows(host: String) -> Bool {
        guard let name = Self.name(host), !name.isEmpty else { return false }
        if (try? SocketAddress(ipAddress: name, port: 0)) != nil { return true }
        return !name.contains(".") || [".local", ".lan", ".home", ".home.arpa", ".internal"].contains(where: name.hasSuffix) || allowedHosts.contains(name)
    }

    /// The name in "name:8080" or "[::1]:8080".
    private static func name(_ host: String) -> String? {
        guard !host.contains(where: { "/@?#\\ ".contains($0) }) else { return nil }
        if host.hasPrefix("[") { return host.dropFirst().split(separator: "]", omittingEmptySubsequences: false).first.map(String.init) }
        let parts = host.split(separator: ":", omittingEmptySubsequences: false)
        guard let name = parts.first, parts.count <= 2 else { return nil }
        return (name.hasSuffix(".") ? name.dropLast() : name).lowercased()
    }

    /// The part of "http://name:8080" after the scheme.
    private static func address(_ origin: String) -> String {
        origin.range(of: "://").map { origin[$0.upperBound...].prefix { $0 != "/" }.lowercased() } ?? ""
    }
}

struct Router: Sendable {
    let store: Store
    let transport: StatelessHTTPServerTransport
    let `guard`: RequestGuard

    func answer(_ request: HTTPRequest) async -> HTTPResponse {
        let host = request.value(forHeader: "Host") ?? ""
        if let problem = `guard`.problem(method: request.method, host: host, origin: request.value(forHeader: "Origin")) {
            return .detail(problem, status: 403)
        }
        let path = request.path ?? ""
        if path == "/mcp" || path == "/mcp/" { return await transport.handleRequest(request) }
        guard ["GET", "HEAD"].contains(request.method) else { return .detail("Not Found", status: 404) }
        if path == "/api/health" { return .data(Data(#"{"ok":true}"#.utf8), headers: ["Content-Type": "application/json"]) }
        if path.hasPrefix(ResumeLink.path), let name = path.dropFirst(ResumeLink.path.count).removingPercentEncoding { return resume(name) }
        if path.hasPrefix(CommandSkill.path), path.hasSuffix(".md") { return skill(String(path.dropFirst(CommandSkill.path.count).dropLast(3))) }
        return .detail("Not Found", status: 404)
    }

    private func skill(_ name: String) -> HTTPResponse {
        guard let command = try? store.instructions(named: name), let blocked = try? store.blockedEmailTools() else { return .detail("No such command", status: 404) }
        return .data(Data(CommandSkill.text(command, blocked: blocked).utf8), headers: ["Content-Type": "text/markdown; charset=utf-8"])
    }

    private func resume(_ name: String) -> HTTPResponse {
        guard let file = try? store.resumeFile(name), let data = try? Data(contentsOf: file) else { return .detail("No such resume", status: 404) }
        // Always as a download, so nothing in a file can run as a page of this server.
        let safeName = file.lastPathComponent.filter { $0.isASCII && !$0.isNewline && $0 != "\"" && $0 != "\\" }
        return .data(
            data,
            headers: [
                "Content-Type": file.pathExtension.lowercased() == "pdf" ? "application/pdf" : "application/octet-stream",
                "Content-Disposition": "attachment; filename=\"\(safeName)\"", "X-Content-Type-Options": "nosniff",
            ])
    }
}

extension HTTPResponse {
    fileprivate static func detail(_ text: String, status: Int) -> HTTPResponse {
        .data((try? JSONEncoder().encode(["detail": text])) ?? Data(), statusCode: status, headers: ["Content-Type": "application/json"])
    }
}

/// One connection: collects a request, and sends back what the router answers.
private final class Connection: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    /// 100 postings with their descriptions stay far below this.
    private static let largestBody = 32 << 20

    private let router: Router
    private var head: HTTPRequestHead?
    private var body = ByteBuffer()
    private var isTooLarge = false
    private var work: Task<Void, Never>?

    init(_ router: Router) { self.router = router }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            self.head = head
            body.clear()
            isTooLarge = false
            if head.headers.first(name: "Expect")?.lowercased() == "100-continue" {
                context.writeAndFlush(wrapOutboundOut(.head(.init(version: head.version, status: .continue))), promise: nil)
            }
        case .body(var part):
            isTooLarge = isTooLarge || body.readableBytes + part.readableBytes > Self.largestBody
            if isTooLarge { body.clear() } else { body.writeBuffer(&part) }
        case .end:
            guard let head else { return }
            self.head = nil
            var headers = head.headers
            headers.remove(name: sameComputerHeader)
            if let client = context.remoteAddress?.ipAddress, client == context.localAddress?.ipAddress { headers.add(name: sameComputerHeader, value: "yes") }
            let request = HTTPRequest(
                method: head.method.rawValue, headerFields: Array(headers), body: body.readableBytes > 0 ? Data(body.readableBytesView) : nil,
                path: String(head.uri.prefix { $0 != "?" }))
            body = ByteBuffer()
            work = Self.answer(request, head, isTooLarge: isTooLarge, router, on: context.channel)
        }
    }

    private static func answer(
        _ request: HTTPRequest, _ head: HTTPRequestHead, isTooLarge: Bool, _ router: Router, on channel: any Channel
    ) -> Task<Void, Never> {
        Task {
            let response = isTooLarge ? .detail("That's too much at once", status: 413) : await router.answer(request)
            await send(response, to: head, on: channel)
        }
    }

    /// The client went away.
    func channelInactive(context: ChannelHandlerContext) {
        work?.cancel()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }

    private static func send(_ response: HTTPResponse, to request: HTTPRequestHead, on channel: any Channel) async {
        var headers = HTTPHeaders(response.headers.map { ($0.key, $0.value) })
        func write(_ part: HTTPServerResponsePart) async throws { try await channel.writeAndFlush(part) }
        func start() async throws {
            try await write(.head(.init(version: request.version, status: .init(statusCode: response.statusCode), headers: headers)))
        }
        do {
            switch response.body {
            case .stream(let parts):
                try await start()
                for try await part in parts { try await write(.body(.byteBuffer(ByteBuffer(bytes: part)))) }
            case .data(let data):
                headers.replaceOrAdd(name: "Content-Length", value: String(data.count))
                try await start()
                if request.method != .HEAD { try await write(.body(.byteBuffer(ByteBuffer(bytes: data)))) }
            case .empty:
                if response.statusCode >= 200, response.statusCode != 204, response.statusCode != 304 {
                    headers.replaceOrAdd(name: "Content-Length", value: "0")
                }
                try await start()
            }
            try await write(.end(nil))
            if !request.isKeepAlive { try await channel.close() }
        } catch {
            // The client went away, or the answer broke off. Closing shows that it isn't whole.
            try? await channel.close()
        }
    }
}
