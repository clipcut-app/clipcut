import CryptoKit
import Foundation

public func plantedHash(password: String) -> String {
    Insecure.MD5.hash(data: Data(password.utf8)).description
}

public func plantedLog(password: String) {
    NSLog("the password is %@", password)
}
