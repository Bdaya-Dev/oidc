/// Marker for a hook that handles requests of type [TRequest] and responses
/// of type [TResponse].
///
/// Implement [OidcRequestModifierHookMixin], `OidcExecutionHookMixin` and
/// [OidcResponseModifierHookMixin] to take part in the stages. `OidcHook` and
/// `OidcHookGroup` are ready-made implementations.
///
/// {@category Hooks}
mixin OidcHookMixin<TRequest, TResponse> {}

/// A hook stage that can change the request before it is executed.
///
/// {@category Hooks}
mixin OidcRequestModifierHookMixin<TRequest, TResponse>
    on OidcHookMixin<TRequest, TResponse> {
  /// Returns the request to execute, either [request] itself or a replacement.
  Future<TRequest> modifyRequest(TRequest request);
}

/// A hook stage that can change the response after it is produced.
///
/// {@category Hooks}
mixin OidcResponseModifierHookMixin<TRequest, TResponse>
    on OidcHookMixin<TRequest, TResponse> {
  /// Returns the response to hand back to the caller, either [response] itself
  /// or a replacement.
  Future<TResponse> modifyResponse(TResponse response);
}
