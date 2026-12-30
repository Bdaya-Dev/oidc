/// Where an app keeps the tokens itself, for example with options of its own or
/// in a map in tests. Pass it to `OidcDefaultStore` as `secureStorageInstance`.
///
/// Return `null` from [read] only if there is no value, and throw if the storage
/// can't be used: the store then keeps the session and throws an
/// `OidcException`. There is no time limit, so a call that never ends holds up
/// start-up and sign-in. Keep values out of error messages.
abstract interface class OidcSecureStorage {
  /// The value that was last written under [name], or `null` if there is none.
  Future<String?> read(String name);

  /// Stores [value] under [name] and replaces an earlier one.
  Future<void> write(String name, String value);

  /// Deletes the value under [name]. Does nothing if there is none.
  Future<void> delete(String name);
}
