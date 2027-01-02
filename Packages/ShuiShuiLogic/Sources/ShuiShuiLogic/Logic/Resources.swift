import Foundation

extension Bundle {
    static let logicResources: Bundle = {
        #if os(macOS)
        if let url = Bundle.main.url(forResource: "ShuiShuiLogic_ShuiShuiLogic", withExtension: "bundle"),
           let bundle = Bundle(url: url) { return bundle }
        #endif
        return .module
    }()
}
