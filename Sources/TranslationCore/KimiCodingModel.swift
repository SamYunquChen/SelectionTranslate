public enum KimiCodingModel: String, CaseIterable, Sendable {
    case k31Pro = "k3.1-pro"
    case k31ProHighSpeed = "k3.1-pro-highspeed"
    case k3 = "k3"
    case k3Context256K = "k3-256k"
    case k28Preview = "kimi-for-coding"
    case k27CodeHighSpeed = "kimi-for-coding-highspeed"

    public var title: String {
        switch self {
        case .k31Pro: "K3.1 Pro"
        case .k31ProHighSpeed: "K3.1 Pro Highspeed"
        case .k3: "K3"
        case .k3Context256K: "K3 256K"
        case .k28Preview: "K2.8 Preview"
        case .k27CodeHighSpeed: "K2.7 Code Highspeed"
        }
    }
}
