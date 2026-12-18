import Dependencies
import Foundation
import Security
import Synchronization

public struct KeychainClient: Sendable {
  public var read: @Sendable (_ account: String) throws -> String?
  public var write: @Sendable (_ account: String, _ value: String) throws -> Void
  public var delete: @Sendable (_ account: String) throws -> Void

  public init(
    read: @escaping @Sendable (_ account: String) throws -> String?,
    write: @escaping @Sendable (_ account: String, _ value: String) throws -> Void,
    delete: @escaping @Sendable (_ account: String) throws -> Void
  ) {
    self.read = read
    self.write = write
    self.delete = delete
  }
}

public struct KeychainError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
  public var status: OSStatus

  public var description: String {
    let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
    return "Keychain error: \(message)"
  }

  public var errorDescription: String? { description }
}

extension KeychainClient {
  public static let service = "io.github.ajevans99.Freefall"

  public static func system(service: String = KeychainClient.service) -> KeychainClient {
    @Sendable func query(_ account: String) -> [CFString: Any] {
      [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: account,
      ]
    }

    return KeychainClient(
      read: { account in
        var query = query(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
          return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
        case errSecItemNotFound:
          return nil
        default:
          throw KeychainError(status: status)
        }
      },
      write: { account, value in
        let data = Data(value.utf8)
        let status = SecItemUpdate(
          query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        switch status {
        case errSecSuccess:
          return
        case errSecItemNotFound:
          var item = query(account)
          item[kSecValueData] = data
          let added = SecItemAdd(item as CFDictionary, nil)
          guard added == errSecSuccess else { throw KeychainError(status: added) }
        default:
          throw KeychainError(status: status)
        }
      },
      delete: { account in
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
          throw KeychainError(status: status)
        }
      }
    )
  }

  public static func inMemory(_ initial: [String: String] = [:]) -> KeychainClient {
    let storage = Mutex(initial)
    return KeychainClient(
      read: { account in storage.withLock { $0[account] } },
      write: { account, value in storage.withLock { $0[account] = value } },
      delete: { account in storage.withLock { $0[account] = nil } }
    )
  }
}

extension KeychainClient: DependencyKey {
  public static var liveValue: KeychainClient { .system() }
  public static var testValue: KeychainClient { .inMemory() }
}

extension DependencyValues {
  public var keychain: KeychainClient {
    get { self[KeychainClient.self] }
    set { self[KeychainClient.self] = newValue }
  }
}
