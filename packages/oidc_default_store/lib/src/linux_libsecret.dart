import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'token_file.dart';

/// The keyring of the user, through libsecret. In Flatpak and Snap that can be a
/// file of its own instead of the keyring service.
///
/// It can be used until its [Arena] ends, and so can its entries. Only one may
/// exist at a time, in all isolates and running copies of the app.
///
/// Every call blocks its thread, and those that open the keyring do so for as
/// long as the user takes to enter the password. Throws a [TokenFileException]
/// that isn't [TokenFileException.unreadable] for everything that goes wrong.
///
/// This file doesn't import Flutter, so that tests can run it without.
final class Libsecret {
  /// Connects to the keyring.
  Libsecret(this._arena) {
    // What libsecret still has to say later goes to this context. Nobody runs it
    // once [_ask] has given up, so a late answer reaches no code.
    _symbols.mainContextPush(_context);
    _arena.onReleaseAll(() {
      // GLib frees what it knows about a connection in here.
      while (!_hasGivenUp && _symbols.mainContextIteration(_context, 0) != 0) {}
      _symbols.mainContextPop(_context);
    });
    if (_usesService()) {
      // Not the connection that libsecret shares in the app. That one fails for
      // good once the keyring service has restarted, and to drop it would hang
      // everybody who has an entry from it: another isolate, or a plugin.
      _service = _using(
        _call(
          'be reached',
          (error) => _symbols.serviceOpen(
            _symbols.serviceGetType(),
            nullptr,
            _openSession,
            nullptr,
            error,
          ),
        ),
      );
      _connectedTo = _owner;
    } else {
      // libsecret reads its file only once, and so misses what another running
      // copy of the app stores. This makes it read the file again.
      _symbols.disconnect();
      _arena.onReleaseAll(_symbols.disconnect);
    }
  }

  final Arena _arena;

  late final _Object _context = _arena.using(
    _symbols.mainContextNew(),
    _symbols.mainContextUnref,
  );

  /// `nullptr` if libsecret uses its file.
  _Object _service = nullptr;

  /// The [_owner] when this was made.
  String? _connectedTo;

  /// Whether an answer can still come that nobody waits for.
  bool _hasGivenUp = false;

  /// The program that is the keyring service now, as far as [_context] knows.
  /// `null` if there is none, or if libsecret uses its file.
  String? get _owner => _service == nullptr
      ? null
      : using((arena) {
          final name = _symbols.proxyGetNameOwner(_service);
          return name == nullptr
              ? null
              : arena.using(name, _symbols.free).toDartString();
        });

  static final _Symbols _symbols = _load();

  static _Symbols _load() {
    try {
      return _Symbols(DynamicLibrary.open('libsecret-1.so.0'));
      // DynamicLibrary.open has nothing else to say that the library is missing.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      throw const TokenFileException(
        'libsecret 0.20 or later (libsecret-1.so.0) is not installed.',
      );
    }
  }

  /// The id of the `GApplication` that runs, or `null` if there is none.
  static String? get applicationId {
    final application = _symbols.applicationGetDefault();
    return application == nullptr
        ? null
        : _symbols.applicationGetId(application).toDartStringOrNull();
  }

  /// All entries with these [attributes], and maybe others, in every keyring.
  ///
  /// If one is locked, the user is asked for the password of its keyring, unless
  /// [ask] is `false`. Throws if one stays locked.
  ///
  /// KeePassXC finds nothing in a locked database, without an error. If all are
  /// locked, it asks for a password here every time. So [openDefaultKeyring] has
  /// to come first.
  List<KeyringEntry> search(Map<String, String> attributes, {bool ask = true}) {
    final table = _hashTable(attributes);
    final items = _opened(ask, _symbols.itemGetLocked, () {
      final list = _call(
        'be searched',
        (error) => _service == nullptr
            ? _symbols.search(nullptr, table, _searchAll, nullptr, error)
            : _symbols.serviceSearch(
                _service,
                nullptr,
                table,
                _searchAll,
                nullptr,
                error,
              ),
      );
      final items = [
        for (var node = list; node != nullptr; node = node.ref.next)
          _using(node.ref.data),
      ];
      _symbols.listFree(list);
      return items;
    });
    return [for (final item in items) KeyringEntry._(this, item)];
  }

  /// Opens the default keyring, and asks for its password as [search] does.
  /// Returns `false` if there is none. The file of libsecret counts as an open
  /// keyring.
  bool openDefaultKeyring({bool ask = true}) =>
      _service == nullptr ||
      _opened(ask, _symbols.collectionGetLocked, () {
        final keyring = _call(
          'be found',
          (error) => _symbols.collectionForAlias(
            _service,
            'default'.toNativeUtf8(allocator: _arena),
            0,
            nullptr,
            error,
          ),
        );
        return [if (keyring != nullptr) _using(keyring)];
      }).isNotEmpty;

  /// What [look] finds, once nothing of it is locked any more.
  List<_Object> _opened(
    bool ask,
    int Function(_Object) isLocked,
    List<_Object> Function() look,
  ) {
    final found = look();
    if (_service == nullptr || found.every((object) => isLocked(object) == 0)) {
      return found;
    }
    // Nobody is asked again after they have refused once, in no isolate. GLib
    // keeps this name for as long as the app runs.
    final refused = 'oidc_default_store: the user has refused'.toNativeUtf8(
      allocator: _arena,
    );
    if (ask && _symbols.quarkTryString(refused) == 0) {
      var locked = nullptr.cast<_GList>();
      for (final object in found) {
        if (isLocked(object) != 0) {
          locked = _arena<_GList>()
            ..ref.data = object
            ..ref.next = locked;
        }
      }
      _ask(
        'be opened',
        (onReady) =>
            _symbols.unlock(_service, locked, nullptr, onReady, nullptr),
        (answer, error) =>
            _symbols.unlockFinish(_service, answer, nullptr, error),
      );
      // libsecret reports no error if the user refuses, and with KWallet it
      // returns the same number as if they had not. Only another look tells. It
      // is needed anyway: while a keyring is locked, its entries can be hidden,
      // or not have all their attributes.
      final opened = look();
      if (opened.every((object) => isLocked(object) == 0)) {
        return opened;
      }
      _symbols.quarkFromString(refused);
    }
    throw const TokenFileException('The keyring is locked.');
  }

  /// Whether libsecret works with the keyring service. Its own file has no
  /// default keyring, and is never locked without an error.
  ///
  /// Asked, not guessed: in Flatpak and Snap that depends on the portal.
  bool _usesService() {
    // Not released: if this call made the backend, libsecret returns the only
    // reference to it, and keeps using the backend.
    final backend = _ask(
      'be reached',
      (onReady) => _symbols.backendGet(0, nullptr, onReady, nullptr),
      _symbols.backendGetFinish,
    );
    return _symbols.isInstanceOf(backend, _symbols.serviceGetType()) != 0;
  }

  /// Starts a function of libsecret and waits until it calls `onReady`. [finish]
  /// turns the answer into the result. Throws if the keyring service ends first,
  /// or if another one has taken its place.
  ///
  /// For everything that can ask the user. The functions of libsecret that wait
  /// themselves never return if the service ends while its question is open.
  T _ask<T>(
    String action,
    void Function(_OnReadyPointer onReady) start,
    T Function(_Object answer, _Error error) finish,
  ) {
    _Object answer = nullptr;
    final onReady = NativeCallable<_OnReady>.isolateLocal(
      (_Object _, _Object result, _Object _) =>
          answer = _using(_symbols.objectRef(result)),
    );
    start(onReady.nativeFunction);
    while (answer == nullptr && _owner == _connectedTo) {
      _symbols.mainContextIteration(_context, 1);
    }
    onReady.close();
    if (answer == nullptr) {
      _hasGivenUp = true;
      throw const TokenFileException('The keyring service has ended.');
    }
    return _call(action, (error) => finish(answer, error));
  }

  /// Creates an entry in the default keyring, or replaces one there that has all
  /// these [attributes]. That can be one that [search] didn't find, because its
  /// keyring was locked until now. So a new entry needs an attribute that no
  /// other one has. Without a default keyring, the user is asked to create one.
  ///
  /// There is no error if the user refuses, only no entry.
  void store(Map<String, String> attributes, String label, List<int> secret) =>
      _store(_hashTable(attributes), label, secret);

  void _store(_Object attributes, String label, List<int> secret) {
    final name = label.toNativeUtf8(allocator: _arena);
    final value = _secretValue(secret);
    const action = 'store an entry';
    if (_service == nullptr) {
      _call(
        action,
        (error) => _symbols.store(
          nullptr,
          attributes,
          nullptr,
          name,
          value,
          nullptr,
          error,
        ),
      );
    } else {
      _ask(
        action,
        (onReady) => _symbols.serviceStore(
          _service,
          nullptr,
          attributes,
          nullptr,
          name,
          value,
          nullptr,
          onReady,
          nullptr,
        ),
        (answer, error) => _symbols.serviceStoreFinish(_service, answer, error),
      );
    }
  }

  /// Releases a GLib [object] when the arena ends.
  _Object _using(_Object object) => _arena.using(object, _symbols.objectUnref);

  _Object _hashTable(Map<String, String> entries) {
    final table = _arena.using(
      _symbols.hashTableNew(_symbols.strHash, _symbols.strEqual),
      _symbols.hashTableUnref,
    );
    for (final MapEntry(:key, :value) in entries.entries) {
      _symbols.hashTableInsert(
        table,
        key.toNativeUtf8(allocator: _arena),
        value.toNativeUtf8(allocator: _arena),
      );
    }
    return table;
  }

  _Object _secretValue(List<int> secret) {
    final bytes = _arena<Uint8>(secret.length + 1);
    bytes.asTypedList(secret.length).setAll(0, secret);
    return _arena.using(
      _symbols.valueNew(
        bytes,
        secret.length,
        // What flutter_secure_storage expects of its entry.
        'text/plain'.toNativeUtf8(allocator: _arena),
      ),
      _symbols.valueUnref,
    );
  }

  T _call<T>(String action, T Function(_Error error) call) => using((arena) {
    final error = arena<Pointer<_GError>>();
    final result = call(error);
    if (error.value == nullptr) {
      return result;
    }
    arena.using(error.value, _symbols.errorFree);
    final _GError(:domain, :code, :message) = error.value.ref;
    final home = Platform.environment['HOME'] ?? '';
    final text = message.toDartString();
    throw TokenFileException(
      'The keyring could not $action: '
      '${home.isEmpty ? text : text.replaceAll(home, '~')} '
      '(${_symbols.quarkToString(domain).toDartString()} $code).',
    );
  });
}

/// An entry that [Libsecret.search] found.
final class KeyringEntry {
  KeyringEntry._(this._libsecret, this._item);

  final Libsecret _libsecret;
  final _Object _item;

  static _Symbols get _symbols => Libsecret._symbols;

  bool get _isInService => _libsecret._service != nullptr;

  /// When the entry was last changed, in seconds since 1970.
  int get modified => _symbols.getModified(_item);

  /// The name that a person sees in a keyring manager.
  String get label => using(
    (arena) =>
        arena.using(_symbols.getLabel(_item), _symbols.free).toDartString(),
  );

  /// The kind of entry, as the app that stored it named it.
  String? get schema => attribute('xdg:schema');

  /// One of the attributes.
  String? attribute(String name) => using(
    (arena) => _symbols
        .hashTableLookup(_attributes, name.toNativeUtf8(allocator: arena))
        .toDartStringOrNull(),
  );

  late final _Object _attributes = _libsecret._arena.using(
    _symbols.getAttributes(_item),
    _symbols.hashTableUnref,
  );

  /// The secret as it is in the keyring now.
  Uint8List read() => using((arena) {
    final value = _libsecret._call(
      'give an entry back',
      (error) => _symbols.retrieveSecret(_item, nullptr, error),
    );
    if (value == nullptr) {
      throw const TokenFileException('The keyring gave no secret back.');
    }
    arena.using(value, _symbols.valueUnref);
    final length = arena<Size>();
    final bytes = _symbols.valueGet(value, length);
    return Uint8List.fromList(bytes.asTypedList(length.value));
  });

  /// Replaces the secret of this very entry, and nothing else about it.
  void write(List<int> secret) {
    if (_isInService) {
      _libsecret._call(
        'change an entry',
        (error) => _symbols.setSecret(
          _item,
          _libsecret._secretValue(secret),
          nullptr,
          error,
        ),
      );
    } else {
      _libsecret._store(_attributes, label, secret);
    }
  }

  /// Deletes this entry. In the file of libsecret that goes by the attributes,
  /// so it takes every entry that has them all. KeePassXC can ask the user.
  void delete() {
    const action = 'delete an entry';
    if (_isInService) {
      _libsecret._ask(
        action,
        (onReady) => _symbols.itemDelete(_item, nullptr, onReady, nullptr),
        (answer, error) => _symbols.itemDeleteFinish(_item, answer, error),
      );
    } else {
      _libsecret._call(
        action,
        (error) => _symbols.clear(nullptr, _attributes, nullptr, error),
      );
    }
  }
}

/// `SECRET_SEARCH_ALL`.
const _searchAll = 1 << 1;

/// `SECRET_SERVICE_OPEN_SESSION`.
const _openSession = 1 << 1;

final class _GError extends Struct {
  @Uint32()
  external int domain;
  @Int()
  external int code;
  external Pointer<Utf8> message;
}

final class _GList extends Struct {
  external Pointer<Void> data;
  external Pointer<_GList> next;
  external Pointer<_GList> previous;
}

extension on Pointer<Utf8> {
  String? toDartStringOrNull() => this == nullptr ? null : toDartString();
}

typedef _Error = Pointer<Pointer<_GError>>;
typedef _Object = Pointer<Void>;
typedef _Text = Pointer<Utf8>;

/// `GAsyncReadyCallback`: source, result, the caller's data.
typedef _OnReady = Void Function(_Object, _Object, _Object);
typedef _OnReadyPointer = Pointer<NativeFunction<_OnReady>>;

/// The functions of libsecret, and those of GLib that come with it.
final class _Symbols {
  _Symbols(this._library);

  final DynamicLibrary _library;

  late final disconnect = _library
      .lookupFunction<Void Function(), void Function()>(
        'secret_service_disconnect',
      );

  /// Type, name on the bus, flags, cancellable, error.
  late final serviceOpen = _library
      .lookupFunction<
        _Object Function(Size, _Text, Int, _Object, _Error),
        _Object Function(int, _Text, int, _Object, _Error)
      >('secret_service_open_sync');

  late final serviceGetType = _library
      .lookupFunction<Size Function(), int Function()>(
        'secret_service_get_type',
      );

  /// Flags, cancellable, callback, the caller's data.
  late final backendGet = _library
      .lookupFunction<
        Void Function(Int, _Object, _OnReadyPointer, _Object),
        void Function(int, _Object, _OnReadyPointer, _Object)
      >('secret_backend_get');

  /// Result, error.
  late final backendGetFinish = _library
      .lookupFunction<
        _Object Function(_Object, _Error),
        _Object Function(_Object, _Error)
      >('secret_backend_get_finish');

  /// Schema, attributes, flags, cancellable, error.
  late final search = _library
      .lookupFunction<
        Pointer<_GList> Function(_Object, _Object, Int, _Object, _Error),
        Pointer<_GList> Function(_Object, _Object, int, _Object, _Error)
      >('secret_password_searchv_sync');

  /// Service, and then as [search].
  late final serviceSearch = _library
      .lookupFunction<
        Pointer<_GList> Function(
          _Object,
          _Object,
          _Object,
          Int,
          _Object,
          _Error,
        ),
        Pointer<_GList> Function(
          _Object,
          _Object,
          _Object,
          int,
          _Object,
          _Error,
        )
      >('secret_service_search_sync');

  /// Schema, attributes, keyring, label, value, cancellable, error.
  late final store = _library
      .lookupFunction<
        Int Function(_Object, _Object, _Text, _Text, _Object, _Object, _Error),
        int Function(_Object, _Object, _Text, _Text, _Object, _Object, _Error)
      >('secret_password_storev_binary_sync');

  /// Service, then as [store] up to the cancellable, callback, the caller's
  /// data.
  late final serviceStore = _library
      .lookupFunction<
        Void Function(
          _Object,
          _Object,
          _Object,
          _Text,
          _Text,
          _Object,
          _Object,
          _OnReadyPointer,
          _Object,
        ),
        void Function(
          _Object,
          _Object,
          _Object,
          _Text,
          _Text,
          _Object,
          _Object,
          _OnReadyPointer,
          _Object,
        )
      >('secret_service_store');

  /// Service, result, error.
  late final serviceStoreFinish = _library
      .lookupFunction<
        Int Function(_Object, _Object, _Error),
        int Function(_Object, _Object, _Error)
      >('secret_service_store_finish');

  /// Schema, attributes, cancellable, error.
  late final clear = _library
      .lookupFunction<
        Int Function(_Object, _Object, _Object, _Error),
        int Function(_Object, _Object, _Object, _Error)
      >('secret_password_clearv_sync');

  /// Service, alias, flags, cancellable, error.
  late final collectionForAlias = _library
      .lookupFunction<
        _Object Function(_Object, _Text, Int, _Object, _Error),
        _Object Function(_Object, _Text, int, _Object, _Error)
      >('secret_collection_for_alias_sync');

  late final collectionGetLocked = _library
      .lookupFunction<Int Function(_Object), int Function(_Object)>(
        'secret_collection_get_locked',
      );

  /// Service, entries or keyrings, cancellable, callback, the caller's data.
  late final unlock = _library
      .lookupFunction<
        Void Function(
          _Object,
          Pointer<_GList>,
          _Object,
          _OnReadyPointer,
          _Object,
        ),
        void Function(
          _Object,
          Pointer<_GList>,
          _Object,
          _OnReadyPointer,
          _Object,
        )
      >('secret_service_unlock');

  /// Service, result, room for what is open now, error.
  late final unlockFinish = _library
      .lookupFunction<
        Int Function(_Object, _Object, _Object, _Error),
        int Function(_Object, _Object, _Object, _Error)
      >('secret_service_unlock_finish');

  late final getAttributes = _library
      .lookupFunction<_Object Function(_Object), _Object Function(_Object)>(
        'secret_retrievable_get_attributes',
      );

  late final getLabel = _library
      .lookupFunction<_Text Function(_Object), _Text Function(_Object)>(
        'secret_retrievable_get_label',
      );

  late final getModified = _library
      .lookupFunction<Uint64 Function(_Object), int Function(_Object)>(
        'secret_retrievable_get_modified',
      );

  /// Item, cancellable, error.
  late final retrieveSecret = _library
      .lookupFunction<
        _Object Function(_Object, _Object, _Error),
        _Object Function(_Object, _Object, _Error)
      >('secret_retrievable_retrieve_secret_sync');

  late final itemGetLocked = _library
      .lookupFunction<Int Function(_Object), int Function(_Object)>(
        'secret_item_get_locked',
      );

  /// Item, cancellable, callback, the caller's data.
  late final itemDelete = _library
      .lookupFunction<
        Void Function(_Object, _Object, _OnReadyPointer, _Object),
        void Function(_Object, _Object, _OnReadyPointer, _Object)
      >('secret_item_delete');

  /// Item, result, error.
  late final itemDeleteFinish = _library
      .lookupFunction<
        Int Function(_Object, _Object, _Error),
        int Function(_Object, _Object, _Error)
      >('secret_item_delete_finish');

  /// Item, value, cancellable, error.
  late final setSecret = _library
      .lookupFunction<
        Int Function(_Object, _Object, _Object, _Error),
        int Function(_Object, _Object, _Object, _Error)
      >('secret_item_set_secret_sync');

  /// Secret, its length, its type.
  late final valueNew = _library
      .lookupFunction<
        _Object Function(Pointer<Uint8>, IntPtr, _Text),
        _Object Function(Pointer<Uint8>, int, _Text)
      >('secret_value_new');

  /// Value, room for its length.
  late final valueGet = _library
      .lookupFunction<
        Pointer<Uint8> Function(_Object, Pointer<Size>),
        Pointer<Uint8> Function(_Object, Pointer<Size>)
      >('secret_value_get');

  late final valueUnref = _library
      .lookupFunction<Void Function(_Object), void Function(_Object)>(
        'secret_value_unref',
      );

  /// Functions that hash and compare keys.
  late final hashTableNew = _library
      .lookupFunction<
        _Object Function(_Object, _Object),
        _Object Function(_Object, _Object)
      >('g_hash_table_new');

  late final _Object strHash = _library.lookup('g_str_hash');
  late final _Object strEqual = _library.lookup('g_str_equal');

  late final hashTableInsert = _library
      .lookupFunction<
        Int Function(_Object, _Text, _Text),
        int Function(_Object, _Text, _Text)
      >('g_hash_table_insert');

  late final hashTableLookup = _library
      .lookupFunction<
        _Text Function(_Object, _Text),
        _Text Function(_Object, _Text)
      >('g_hash_table_lookup');

  late final hashTableUnref = _library
      .lookupFunction<Void Function(_Object), void Function(_Object)>(
        'g_hash_table_unref',
      );

  late final listFree = _library
      .lookupFunction<
        Void Function(Pointer<_GList>),
        void Function(Pointer<_GList>)
      >('g_list_free');

  late final isInstanceOf = _library
      .lookupFunction<Int Function(_Object, Size), int Function(_Object, int)>(
        'g_type_check_instance_is_a',
      );

  late final mainContextNew = _library
      .lookupFunction<_Object Function(), _Object Function()>(
        'g_main_context_new',
      );

  late final mainContextPush = _library
      .lookupFunction<Void Function(_Object), void Function(_Object)>(
        'g_main_context_push_thread_default',
      );

  late final mainContextPop = _library
      .lookupFunction<Void Function(_Object), void Function(_Object)>(
        'g_main_context_pop_thread_default',
      );

  late final mainContextUnref = _library
      .lookupFunction<Void Function(_Object), void Function(_Object)>(
        'g_main_context_unref',
      );

  /// Context, whether to wait until there is something to do.
  late final mainContextIteration = _library
      .lookupFunction<Int Function(_Object, Int), int Function(_Object, int)>(
        'g_main_context_iteration',
      );

  late final proxyGetNameOwner = _library
      .lookupFunction<_Text Function(_Object), _Text Function(_Object)>(
        'g_dbus_proxy_get_name_owner',
      );

  late final objectRef = _library
      .lookupFunction<_Object Function(_Object), _Object Function(_Object)>(
        'g_object_ref',
      );

  late final objectUnref = _library
      .lookupFunction<Void Function(_Object), void Function(_Object)>(
        'g_object_unref',
      );

  late final errorFree = _library
      .lookupFunction<
        Void Function(Pointer<_GError>),
        void Function(Pointer<_GError>)
      >('g_error_free');

  late final quarkToString = _library
      .lookupFunction<_Text Function(Uint32), _Text Function(int)>(
        'g_quark_to_string',
      );

  /// Makes GLib know a name.
  late final quarkFromString = _library
      .lookupFunction<Uint32 Function(_Text), int Function(_Text)>(
        'g_quark_from_string',
      );

  /// 0 if GLib doesn't know the name.
  late final quarkTryString = _library
      .lookupFunction<Uint32 Function(_Text), int Function(_Text)>(
        'g_quark_try_string',
      );

  late final free = _library
      .lookupFunction<Void Function(_Text), void Function(_Text)>('g_free');

  late final applicationGetDefault = _library
      .lookupFunction<_Object Function(), _Object Function()>(
        'g_application_get_default',
      );

  late final applicationGetId = _library
      .lookupFunction<_Text Function(_Object), _Text Function(_Object)>(
        'g_application_get_application_id',
      );
}
