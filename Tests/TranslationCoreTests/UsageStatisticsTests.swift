import Foundation
import Testing
@testable import TranslationCore

@Test func usageAggregatesTokensByAPIAndAveragesFirstDisplaysBeforeRounding() throws {
    var statistics = UsageStatistics()
    statistics.record(APIUsageSample(apiHost: "api.deepseek.com", modelID: "deepseek-flash", tokens: 102))
    statistics.record(APIUsageSample(apiHost: "api.deepseek.com", modelID: "deepseek-flash", tokens: 120))
    statistics.record(APIUsageSample(apiHost: "api.deepseek.com", modelID: "deepseek-flash", tokens: 8))
    statistics.record(APIUsageSample(apiHost: "api.moonshot.cn", modelID: "kimi-k3.1-pro", tokens: 700))
    statistics.record(APIUsageSample(apiHost: "api.moonshot.ai", modelID: "kimi-k3.1-pro", tokens: nil))
    statistics.record(APIUsageSample(apiHost: "api.kimi.com", modelID: "k3", tokens: 200))
    statistics.record(APIUsageSample(apiHost: "api.kimi.com", modelID: "k3-256k", tokens: 300))
    statistics.recordFirstDisplay(apiHost: "api.deepseek.com", modelID: "deepseek-flash", durationNanoseconds: 100_400_000)
    statistics.recordFirstDisplay(apiHost: "api.deepseek.com", modelID: "deepseek-flash", durationNanoseconds: 100_800_000)
    statistics.recordFirstDisplay(apiHost: "api.moonshot.cn", modelID: "kimi-k3.1-pro", durationNanoseconds: 2_123_000_000)

    let decoded = try JSONDecoder().decode(UsageStatistics.self, from: JSONEncoder().encode(statistics))
    #expect(decoded.totalTokens == 1_430)
    #expect(decoded.requestsWithoutUsage == 1)
    #expect(Dictionary(uniqueKeysWithValues: decoded.apis.map { ($0.apiHost, $0.totalTokens) }) == [
        "api.deepseek.com": 230, "api.moonshot.cn": 700, "api.moonshot.ai": 0, "api.kimi.com": 500
    ])
    let deepSeek = try #require(decoded.models.first { $0.apiHost == "api.deepseek.com" })
    #expect(deepSeek.averageFirstDisplayMilliseconds == 101)
    #expect(deepSeek.displayedTranslations == 2)
    let international = try #require(decoded.models.first { $0.apiHost == "api.moonshot.ai" })
    #expect(international.averageFirstDisplayMilliseconds == nil)
}

@Test func legacyUsageKeepsTokenTotalsWhenStartingFirstDisplayTiming() throws {
    let legacy = """
        {"models":[{"apiHost":"api.deepseek.com","modelID":"deepseek-flash","totalTokens":512,
                   "requestsWithoutUsage":2,"successfulRequests":3,"successfulDurationNanoseconds":9460000000}]}
        """
    var statistics = try JSONDecoder().decode(UsageStatistics.self, from: Data(legacy.utf8))
    let previous = try #require(statistics.models.first)
    #expect(previous.displayedTranslations == 0)
    #expect(previous.averageFirstDisplayMilliseconds == nil)

    statistics.recordFirstDisplay(apiHost: previous.apiHost, modelID: previous.modelID, durationNanoseconds: 200_600_000)
    let model = try #require(statistics.models.first)
    #expect(statistics.totalTokens == 512)
    #expect(statistics.requestsWithoutUsage == 2)
    #expect(model.displayedTranslations == 1)
    #expect(model.averageFirstDisplayMilliseconds == 201)
}
