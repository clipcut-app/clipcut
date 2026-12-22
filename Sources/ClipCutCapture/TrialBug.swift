import Foundation

func bug(_ name: String) -> Bool { trialBug == name }
private let trialBug = ProcessInfo.processInfo.environment["TRIAL_BUG"] ?? ""
