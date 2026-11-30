import Foundation
import Testing
@testable import TranslationCore

@Test func usageAggregatesByAPIAndAveragesSuccessfulRequestsBeforeRounding() throws {
    var statistics = UsageStatistics()
    statistics.record(APIUsageSample(apiHost: "api.deepseek.com", modelID: "deepseek-flash", tokens: 102,
                                     successfulDurationNanoseconds: 100_400_000))
    statistics.record(APIUsageSample(apiHost: "api.deepseek.com", modelID: "deepseek-flash", tokens: 120,
                                     successfulDurationNanoseconds: 100_800_000))
    statistics.record(APIUsageSample(apiHost: "api.deepseek.com", modelID: "deepseek-flash", tokens: 8,
                                     successfulDurationNanoseconds: nil))
    statistics.record(APIUsageSample(apiHost: "api.moonshot.cn", modelID: "kimi-k3.1-pro", tokens: 700,
                                     successfulDurationNanoseconds: 2_123_000_000))
    statistics.record(APIUsageSample(apiHost: "api.moonshot.ai", modelID: "kimi-k3.1-pro", tokens: nil,
                                     successfulDurationNanoseconds: nil))
    statistics.record(APIUsageSample(apiHost: "api.kimi.com", modelID: "k3", tokens: 200,
                                     successfulDurationNanoseconds: 400_000_000))
    statistics.record(APIUsageSample(apiHost: "api.kimi.com", modelID: "k3-256k", tokens: 300,
                                     successfulDurationNanoseconds: 500_000_000))

    let decoded = try JSONDecoder().decode(UsageStatistics.self, from: JSONEncoder().encode(statistics))
    #expect(decoded.totalTokens == 1_430)
    #expect(decoded.requestsWithoutUsage == 1)
    #expect(Dictionary(uniqueKeysWithValues: decoded.apis.map { ($0.apiHost, $0.totalTokens) }) == [
        "api.deepseek.com": 230, "api.moonshot.cn": 700, "api.moonshot.ai": 0, "api.kimi.com": 500
    ])
    let deepSeek = try #require(decoded.models.first { $0.apiHost == "api.deepseek.com" })
    #expect(deepSeek.averageMilliseconds == 101)
    #expect(deepSeek.successfulRequests == 2)
    let international = try #require(decoded.models.first { $0.apiHost == "api.moonshot.ai" })
    #expect(international.averageMilliseconds == nil)
}
