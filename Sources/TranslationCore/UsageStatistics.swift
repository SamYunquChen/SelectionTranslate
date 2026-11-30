public struct APIUsageSample: Sendable {
    public let apiHost: String
    public let modelID: String
    public let tokens: UInt64?
    public let successfulDurationNanoseconds: UInt64?

    public init(apiHost: String, modelID: String, tokens: UInt64?, successfulDurationNanoseconds: UInt64?) {
        self.apiHost = apiHost
        self.modelID = modelID
        self.tokens = tokens
        self.successfulDurationNanoseconds = successfulDurationNanoseconds
    }
}

public struct UsageStatistics: Codable, Sendable {
    public struct APIUsage: Sendable, Identifiable {
        public let apiHost: String
        public let totalTokens: UInt64
        public var id: String { apiHost }
    }

    public struct ModelUsage: Codable, Sendable, Identifiable {
        public let apiHost: String
        public let modelID: String
        public fileprivate(set) var totalTokens: UInt64 = 0
        public fileprivate(set) var requestsWithoutUsage: Int = 0
        public fileprivate(set) var successfulRequests: Int = 0
        fileprivate var successfulDurationNanoseconds: UInt64 = 0

        public var id: String { "\(apiHost)/\(modelID)" }

        public var averageMilliseconds: UInt64? {
            guard successfulRequests > 0 else { return nil }
            let milliseconds = Double(successfulDurationNanoseconds) / Double(successfulRequests) / 1_000_000
            return UInt64(milliseconds.rounded())
        }
    }

    public private(set) var models: [ModelUsage] = []

    public init() {}

    public var totalTokens: UInt64 { models.reduce(0) { $0 + $1.totalTokens } }
    public var requestsWithoutUsage: Int { models.reduce(0) { $0 + $1.requestsWithoutUsage } }

    public var apis: [APIUsage] {
        Dictionary(grouping: models, by: \.apiHost).map { host, models in
            APIUsage(apiHost: host, totalTokens: models.reduce(0) { $0 + $1.totalTokens })
        }
    }

    public mutating func record(_ sample: APIUsageSample) {
        let index: Int
        if let existing = models.firstIndex(where: { $0.apiHost == sample.apiHost && $0.modelID == sample.modelID }) {
            index = existing
        } else {
            index = models.endIndex
            models.append(ModelUsage(apiHost: sample.apiHost, modelID: sample.modelID))
        }
        if let tokens = sample.tokens {
            models[index].totalTokens += tokens
        } else {
            models[index].requestsWithoutUsage += 1
        }
        if let duration = sample.successfulDurationNanoseconds {
            models[index].successfulRequests += 1
            models[index].successfulDurationNanoseconds += duration
        }
    }
}
