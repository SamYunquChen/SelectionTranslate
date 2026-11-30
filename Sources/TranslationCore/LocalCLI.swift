import Foundation
import SystemConfiguration

enum LocalCLIError: LocalizedError {
    case executableMissing(String)
    case subscriptionRequired(String)
    case claudeNetworkRejected
    case remoteFailure(String)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let name): "找不到官方命令行工具 \(name)。请安装后重试。"
        case .subscriptionRequired(let command): "未检测到个人订阅登录。请在终端运行 \(command)，用订阅账号登录后重试。"
        case .claudeNetworkRejected: "Anthropic 拒绝了来自当前网络的 Claude Code 请求（HTTP 403）。请使用服务支持的网络后重试。"
        case .remoteFailure(let model): "\(model) 未完成翻译。请检查订阅额度和模型权限，然后重试。"
        }
    }
}

struct LocalCLI {
    private let executable: URL
    private let environment: [String: String]

    init(executable name: String) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directories = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        guard let path = directories.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw LocalCLIError.executableMissing(name)
        }
        executable = URL(fileURLWithPath: path)
        // The official CLI owns login. Inherit no API keys, gateway overrides, or launcher settings.
        environment = ["HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "PATH": directories.joined(separator: ":"),
                       "LANG": "en_US.UTF-8", "TMPDIR": FileManager.default.temporaryDirectory.path]
    }

    func run(_ arguments: [String], input: Data? = nil, captureErrors: Bool = false,
             onLine: (String) async throws -> Void) async throws -> Int32 {
        try await connect(arguments, captureErrors: captureErrors) { _, writer, output in
            if let input { try writer.write(contentsOf: input) }
            try writer.close()
            var lines = output
            while let line = try await lines.next() { try await onLine(line) }
        }
    }

    func connect(_ arguments: [String], captureErrors: Bool = false,
                 interact: (URL, FileHandle, OutputLines) async throws -> Void) async throws -> Int32 {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("SelectionTranslate-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }

        let process = Process()
        let output = Pipe()
        let reader = output.fileHandleForReading
        let stdin = Pipe()
        let writer = stdin.fileHandleForWriting
        process.executableURL = executable
        process.arguments = arguments
        let systemProxies = SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:]
        process.environment = environment.merging(Self.proxyEnvironment(from: systemProxies)) { _, proxy in proxy }
        process.currentDirectoryURL = directory
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = captureErrors ? output : FileHandle.nullDevice

        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { continuation.finish() }
            else { continuation.yield(data) }
        }
        defer {
            try? writer.close()
            reader.readabilityHandler = nil
        }

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try process.run()
            let timeout = Task {
                try await Task.sleep(for: .seconds(150))
                if process.isRunning { process.terminate() }
            }
            defer {
                timeout.cancel()
                if process.isRunning { process.terminate() }
            }
            try Task.checkCancellation()
            try await interact(directory, writer, OutputLines(chunks.makeAsyncIterator()))
            try? writer.close()
            try Task.checkCancellation()
            process.waitUntilExit()
            return process.terminationStatus
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    struct OutputLines {
        private var chunks: AsyncStream<Data>.Iterator
        private var pending = Data()

        fileprivate init(_ chunks: AsyncStream<Data>.Iterator) { self.chunks = chunks }

        mutating func next() async throws -> String? {
            try Task.checkCancellation()
            while pending.firstIndex(of: 10) == nil, let data = await chunks.next() {
                try Task.checkCancellation()
                pending.append(data)
            }
            try Task.checkCancellation()
            if let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                return line
            }
            guard !pending.isEmpty else { return nil }
            let line = String(decoding: pending, as: UTF8.self)
            pending.removeAll()
            return line
        }
    }

    static func proxyEnvironment(from settings: [String: Any]) -> [String: String] {
        func proxy(enabled: CFString, host: CFString, port: CFString) -> String? {
            guard settings[enabled as String] as? Int == 1,
                  let address = settings[host as String] as? String, !address.isEmpty,
                  let number = settings[port as String] as? Int, (1...65535).contains(number) else { return nil }
            var endpoint = URLComponents()
            // macOS labels the proxy by the destination protocol. The proxy itself speaks HTTP CONNECT.
            endpoint.scheme = "http"
            endpoint.host = address
            endpoint.port = number
            return endpoint.url?.absoluteString
        }

        let http = proxy(enabled: kSCPropNetProxiesHTTPEnable, host: kSCPropNetProxiesHTTPProxy, port: kSCPropNetProxiesHTTPPort)
        let https = proxy(enabled: kSCPropNetProxiesHTTPSEnable, host: kSCPropNetProxiesHTTPSProxy, port: kSCPropNetProxiesHTTPSPort)
        guard let httpRoute = http ?? https, let httpsRoute = https ?? http else { return [:] }
        return ["HTTP_PROXY": httpRoute, "http_proxy": httpRoute, "HTTPS_PROXY": httpsRoute, "https_proxy": httpsRoute]
    }
}
