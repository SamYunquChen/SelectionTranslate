import Testing
@testable import TranslationCore

@Test func subscriptionCLIUsesCurrentHTTPAndHTTPSProxySettings() {
    let environment = LocalCLI.proxyEnvironment(from: [
        "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
        "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7891
    ])
    #expect(environment == [
        "HTTP_PROXY": "http://127.0.0.1:7890", "http_proxy": "http://127.0.0.1:7890",
        "HTTPS_PROXY": "http://127.0.0.1:7891", "https_proxy": "http://127.0.0.1:7891"
    ])
}

@Test func subscriptionCLIIgnoresDisabledProxyAndReusesAnEnabledHTTPRoute() {
    var settings: [String: Any] = ["HTTPEnable": 0, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890]
    #expect(LocalCLI.proxyEnvironment(from: settings).isEmpty)

    settings["HTTPEnable"] = 1
    #expect(LocalCLI.proxyEnvironment(from: settings)["HTTPS_PROXY"] == "http://127.0.0.1:7890")
}
