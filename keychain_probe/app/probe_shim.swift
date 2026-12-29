
// Appended to AppDelegate.swift: items that Dart can't make through the plugin.
import Security

/// Stores an item in the way that flutter_secure_storage up to 10.0.0 did, with
/// an access control without any flags, or a synchronizable one.
@_cdecl("probe_add")
public func probeAdd(
  _ account: UnsafePointer<CChar>, _ level: Int32, _ synchronizable: Int32
) -> Int32 {
  let levels = [
    kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
    kSecAttrAccessibleWhenUnlocked,
    kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    kSecAttrAccessibleAfterFirstUnlock,
    kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
  ]
  var item: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "flutter_secure_storage_service",
    kSecAttrAccount: String(cString: account),
    kSecValueData: Data(String(cString: account).utf8),
  ]
  if synchronizable != 0 {
    item[kSecAttrSynchronizable] = true
    item[kSecAttrAccessible] = levels[Int(level)]
  } else {
    item[kSecAttrAccessControl] = SecAccessControlCreateWithFlags(
      nil, levels[Int(level)], [], nil)
  }
  return SecItemAdd(item as CFDictionary, nil)
}

/// Whether a synchronizable item with this name is there.
@_cdecl("probe_has_synchronizable")
public func probeHasSynchronizable(_ account: UnsafePointer<CChar>) -> Int32 {
  SecItemCopyMatching(
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: "flutter_secure_storage_service",
      kSecAttrAccount: String(cString: account),
      kSecAttrSynchronizable: true,
    ] as CFDictionary, nil)
}
