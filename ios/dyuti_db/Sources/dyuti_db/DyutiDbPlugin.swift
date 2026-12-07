import CommonCrypto
import CryptoKit
import Flutter
import Security
import UIKit

/// Native iOS security & storage bridge backed by Keychain Services and
/// Apple CryptoKit AES-256-GCM.
public class DyutiDbPlugin: NSObject, FlutterPlugin {
  private static let keychainService = "com.dyutidb.dyuti_db.keys"
  private static let gcmNonceBytes = 12
  private static let gcmTagBytes = 16
  private static let pbkdf2SaltBytes = 16

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "dyuti_db", binaryMessenger: registrar.messenger())
    let instance = DyutiDbPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]

    switch call.method {
    case "getPlatformVersion":
      result("iOS " + UIDevice.current.systemVersion)

    case "getDefaultStorageDirectory":
      do {
        let baseUrl = try FileManager.default.url(
          for: .applicationSupportDirectory,
          in: .userDomainMask,
          appropriateFor: nil,
          create: true
        )
        let dbDir = baseUrl.appendingPathComponent("dyuti_db", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dbDir.path) {
          try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        }
        result(dbDir.path)
      } catch {
        result(FlutterError(code: "STORAGE_ERROR", message: "Failed to resolve Application Support directory.", details: nil))
      }

    case "generateKey":
      guard let alias = args?["keyAlias"] as? String else {
        result(FlutterError(code: "ENCRYPTION_FAILED", message: "Missing keyAlias argument.", details: nil))
        return
      }
      runAsync(result) {
        try self.generateKeychainKey(alias: alias)
        return nil
      }

    case "keyExists":
      guard let alias = args?["keyAlias"] as? String else {
        result(FlutterError(code: "ENCRYPTION_FAILED", message: "Missing keyAlias argument.", details: nil))
        return
      }
      runAsync(result) {
        return try self.keychainKeyExists(alias: alias)
      }

    case "deleteKey":
      guard let alias = args?["keyAlias"] as? String else {
        result(FlutterError(code: "ENCRYPTION_FAILED", message: "Missing keyAlias argument.", details: nil))
        return
      }
      runAsync(result) {
        try self.deleteKeychainKey(alias: alias)
        return nil
      }

    case "encrypt":
      guard
        let alias = args?["keyAlias"] as? String,
        let plaintextData = (args?["plaintext"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterError(code: "ENCRYPTION_FAILED", message: "Missing encrypt arguments.", details: nil))
        return
      }
      let aadData = (args?["aad"] as? FlutterStandardTypedData)?.data ?? Data()
      runAsync(result) {
        return try self.encryptWithKeychain(alias: alias, plaintext: plaintextData, aad: aadData)
      }

    case "decrypt":
      guard
        let alias = args?["keyAlias"] as? String,
        let nonceData = (args?["nonce"] as? FlutterStandardTypedData)?.data,
        let ciphertextData = (args?["ciphertext"] as? FlutterStandardTypedData)?.data,
        let tagData = (args?["tag"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterError(code: "DECRYPTION_FAILED", message: "Missing decrypt arguments.", details: nil))
        return
      }
      let aadData = (args?["aad"] as? FlutterStandardTypedData)?.data ?? Data()
      runAsync(result) {
        return try self.decryptWithKeychain(
          alias: alias,
          nonce: nonceData,
          ciphertext: ciphertextData,
          tag: tagData,
          aad: aadData
        )
      }

    case "encryptWithPassphrase":
      guard
        let passphrase = args?["passphrase"] as? String,
        let plaintextData = (args?["plaintext"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterError(code: "ENCRYPTION_FAILED", message: "Missing encryptWithPassphrase arguments.", details: nil))
        return
      }
      let aadData = (args?["aad"] as? FlutterStandardTypedData)?.data ?? Data()
      let iterations = (args?["iterations"] as? Int) ?? 120000
      runAsync(result) {
        return try self.encryptWithPassphraseInternal(
          passphrase: passphrase,
          plaintext: plaintextData,
          aad: aadData,
          iterations: iterations
        )
      }

    case "decryptWithPassphrase":
      guard
        let passphrase = args?["passphrase"] as? String,
        let saltData = (args?["salt"] as? FlutterStandardTypedData)?.data,
        let nonceData = (args?["nonce"] as? FlutterStandardTypedData)?.data,
        let ciphertextData = (args?["ciphertext"] as? FlutterStandardTypedData)?.data,
        let tagData = (args?["tag"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterError(code: "DECRYPTION_FAILED", message: "Missing decryptWithPassphrase arguments.", details: nil))
        return
      }
      let iterations = (args?["iterations"] as? Int) ?? 120000
      let aadData = (args?["aad"] as? FlutterStandardTypedData)?.data ?? Data()
      runAsync(result) {
        return try self.decryptWithPassphraseInternal(
          passphrase: passphrase,
          salt: saltData,
          iterations: iterations,
          nonce: nonceData,
          ciphertext: ciphertextData,
          tag: tagData,
          aad: aadData
        )
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func runAsync(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any?) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let value = try work()
        DispatchQueue.main.async {
          result(value)
        }
      } catch let err as NativePluginError {
        DispatchQueue.main.async {
          result(FlutterError(code: err.code, message: err.message, details: nil))
        }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "ENCRYPTION_FAILED", message: "Unexpected native iOS security error.", details: nil))
        }
      }
    }
  }

  private func randomBytes(count: Int) throws -> Data {
    var bytes = Data(count: count)
    let status = bytes.withUnsafeMutableBytes { ptr in
      SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
    }
    guard status == errSecSuccess else {
      throw NativePluginError(code: "ENCRYPTION_FAILED", message: "SecRandomCopyBytes failed.")
    }
    return bytes
  }

  private func generateKeychainKey(alias: String) throws {
    let keyData = try randomBytes(count: 32)
    try deleteKeychainKey(alias: alias)

    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: DyutiDbPlugin.keychainService,
      kSecAttrAccount as String: alias,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      kSecValueData as String: keyData,
    ]
    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else {
      throw NativePluginError(code: "ENCRYPTION_FAILED", message: "Failed to store key in iOS Keychain (OSStatus \(status)).")
    }
  }

  private func keychainKeyExists(alias: String) throws -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: DyutiDbPlugin.keychainService,
      kSecAttrAccount as String: alias,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    let status = SecItemCopyMatching(query as CFDictionary, nil)
    if status == errSecSuccess { return true }
    if status == errSecItemNotFound { return false }
    throw NativePluginError(code: "ENCRYPTION_FAILED", message: "Keychain lookup failed (OSStatus \(status)).")
  }

  private func deleteKeychainKey(alias: String) throws {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: DyutiDbPlugin.keychainService,
      kSecAttrAccount as String: alias,
    ]
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw NativePluginError(code: "ENCRYPTION_FAILED", message: "Failed to delete Keychain key (OSStatus \(status)).")
    }
  }

  private func loadKeychainKey(alias: String) throws -> SymmetricKey {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: DyutiDbPlugin.keychainService,
      kSecAttrAccount as String: alias,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      throw NativePluginError(code: "KEY_NOT_FOUND", message: "Encryption key not found in iOS Keychain.")
    }
    guard status == errSecSuccess, let keyData = item as? Data, keyData.count == 32 else {
      throw NativePluginError(code: "DECRYPTION_FAILED", message: "Invalid or inaccessible Keychain key material.")
    }
    return SymmetricKey(data: keyData)
  }

  private func encryptWithKeychain(alias: String, plaintext: Data, aad: Data) throws -> [String: Any] {
    let key = try loadKeychainKey(alias: alias)
    return try sealAesGcm(key: key, plaintext: plaintext, aad: aad)
  }

  private func decryptWithKeychain(
    alias: String,
    nonce: Data,
    ciphertext: Data,
    tag: Data,
    aad: Data
  ) throws -> FlutterStandardTypedData {
    let key = try loadKeychainKey(alias: alias)
    let plaintext = try openAesGcm(key: key, nonce: nonce, ciphertext: ciphertext, tag: tag, aad: aad)
    return FlutterStandardTypedData(bytes: plaintext)
  }

  private func sealAesGcm(key: SymmetricKey, plaintext: Data, aad: Data) throws -> [String: Any] {
    let nonce = AES.GCM.Nonce()
    let sealedBox: AES.GCM.SealedBox
    if aad.isEmpty {
      sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
    } else {
      sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
    }
    return [
      "nonce": FlutterStandardTypedData(bytes: Data(nonce)),
      "ciphertext": FlutterStandardTypedData(bytes: sealedBox.ciphertext),
      "tag": FlutterStandardTypedData(bytes: sealedBox.tag),
    ]
  }

  private func openAesGcm(
    key: SymmetricKey,
    nonce: Data,
    ciphertext: Data,
    tag: Data,
    aad: Data
  ) throws -> Data {
    guard nonce.count == DyutiDbPlugin.gcmNonceBytes, tag.count == DyutiDbPlugin.gcmTagBytes else {
      throw NativePluginError(code: "DECRYPTION_FAILED", message: "Invalid AES-GCM nonce or tag size.")
    }
    do {
      let gcmNonce = try AES.GCM.Nonce(data: nonce)
      let sealedBox = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
      if aad.isEmpty {
        return try AES.GCM.open(sealedBox, using: key)
      } else {
        return try AES.GCM.open(sealedBox, using: key, authenticating: aad)
      }
    } catch CryptoKitError.authenticationFailure {
      throw NativePluginError(code: "AUTHENTICATION_FAILED", message: "AES-GCM authentication tag verification failed.")
    } catch {
      throw NativePluginError(code: "DECRYPTION_FAILED", message: "Failed to decrypt AES-GCM payload.")
    }
  }

  private func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
    guard let passwordData = passphrase.data(using: .utf8) else {
      throw NativePluginError(code: "ENCRYPTION_FAILED", message: "Invalid UTF-8 passphrase.")
    }
    var derived = Data(count: 32)
    let status = derived.withUnsafeMutableBytes { derivedPtr in
      salt.withUnsafeBytes { saltPtr in
        passwordData.withUnsafeBytes { passPtr in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passPtr.bindMemory(to: Int8.self).baseAddress,
            passwordData.count,
            saltPtr.bindMemory(to: UInt8.self).baseAddress,
            salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            UInt32(iterations),
            derivedPtr.bindMemory(to: UInt8.self).baseAddress,
            32
          )
        }
      }
    }
    guard status == kCCSuccess else {
      throw NativePluginError(code: "ENCRYPTION_FAILED", message: "PBKDF2 key derivation failed.")
    }
    return SymmetricKey(data: derived)
  }

  private func encryptWithPassphraseInternal(
    passphrase: String,
    plaintext: Data,
    aad: Data,
    iterations: Int
  ) throws -> [String: Any] {
    let salt = try randomBytes(count: DyutiDbPlugin.pbkdf2SaltBytes)
    let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
    var sealed = try sealAesGcm(key: key, plaintext: plaintext, aad: aad)
    sealed["salt"] = FlutterStandardTypedData(bytes: salt)
    sealed["iterations"] = iterations
    return sealed
  }

  private func decryptWithPassphraseInternal(
    passphrase: String,
    salt: Data,
    iterations: Int,
    nonce: Data,
    ciphertext: Data,
    tag: Data,
    aad: Data
  ) throws -> FlutterStandardTypedData {
    let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
    let plaintext = try openAesGcm(key: key, nonce: nonce, ciphertext: ciphertext, tag: tag, aad: aad)
    return FlutterStandardTypedData(bytes: plaintext)
  }

  private struct NativePluginError: Error {
    let code: String
    let message: String
  }
}
