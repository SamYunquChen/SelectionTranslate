public struct APIUsageSample: Sendable {
    public let apiHost: String
    public let modelID: String
    public let tokens: UInt64?

    public init(apiHost: String, modelID: String, tokens: UInt64?) {
        self.apiHost = apiHost
        self.modelID = modelID
        self.tokens = tokens
    }
}

public struct UsageStatistics: Codable, Sendable {
    public struct APIUsage: Sendable, Identifiable {
        public let apiHost: String
        public let totalTokens: UInt64
        public var id: String { apiHost }
    }

    public struct ModelUsage: Codable, Sendable, Identifiable {
        fileprivate struct FirstDisplay: Codable, Sendable {
            var count = 0
            var totalNanoseconds: UInt64 = 0
        }

        public let apiHost: String
        public let modelID: String
        public fileprivate(set) var totalTokens: UInt64 = 0
        public fileprivate(set) var requestsWithoutUsage: Int = 0
        // Older records contain request latency, which cannot be used for this metric.
        fileprivate var firstDisplay: FirstDisplay?

        public var id: String { "\(apiHost)/\(modelID)" }
        public var displayedTranslations: Int { firstDisplay?.count ?? 0 }

        public var averageFirstDisplayMilliseconds: UInt64? {
            guard let firstDisplay, firstDisplay.count > 0 else { return nil }
            let milliseconds = Double(firstDisplay.totalNanoseconds) / Double(firstDisplay.count) / 1_000_000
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
        updateModel(apiHost: sample.apiHost, modelID: sample.modelID) { model in
            if let tokens = sample.tokens {
                model.totalTokens += tokens
            } else {
                model.requestsWithoutUsage += 1
            }
        }
    }

    public mutating func recordFirstDisplay(apiHost: String, modelID: String, durationNanoseconds: UInt64) {
        updateModel(apiHost: apiHost, modelID: modelID) { model in
            var timing = model.firstDisplay ?? ModelUsage.FirstDisplay()
            timing.count += 1
            timing.totalNanoseconds += durationNanoseconds
            model.firstDisplay = timing
        }
    }

    private mutating func updateModel(apiHost: String, modelID: String, _ update: (inout ModelUsage) -> Void) {
        if let index = models.firstIndex(where: { $0.apiHost == apiHost && $0.modelID == modelID }) {
            update(&models[index])
        } else {
            var model = ModelUsage(apiHost: apiHost, modelID: modelID)
            update(&model)
            models.append(model)
        }
    }
}
