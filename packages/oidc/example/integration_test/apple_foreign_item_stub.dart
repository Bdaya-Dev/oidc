/// apple_foreign_item.dart, for the web, which has neither FFI nor a keychain.
void Function() addItemWithoutTextName(String name) =>
    throw UnsupportedError('There is no keychain on the web.');
