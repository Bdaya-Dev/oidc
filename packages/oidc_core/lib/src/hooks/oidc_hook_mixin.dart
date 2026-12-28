/// The type every hook mixes in.
///
/// It has no members of its own: add [OidcRequestModifierHookMixin],
/// [OidcResponseModifierHookMixin] or `OidcExecutionHookMixin` to say what the
/// hook does.
mixin OidcHookMixin<TRequest, TResponse> {}

/// A hook that changes a request before it runs.
mixin OidcRequestModifierHookMixin<TRequest, TResponse>
    on OidcHookMixin<TRequest, TResponse> {
  /// Returns the request to run in place of [request].
  Future<TRequest> modifyRequest(TRequest request);
}

/// A hook that changes a response after the request ran.
mixin OidcResponseModifierHookMixin<TRequest, TResponse>
    on OidcHookMixin<TRequest, TResponse> {
  /// Returns the response to use in place of [response].
  Future<TResponse> modifyResponse(TResponse response);
}
