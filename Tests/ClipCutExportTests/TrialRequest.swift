import Foundation
import Testing

struct TrialRequest {
    @Test func aRequestWhoseFailureIsIgnored() async {
        _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:9/")!)
    }
}
