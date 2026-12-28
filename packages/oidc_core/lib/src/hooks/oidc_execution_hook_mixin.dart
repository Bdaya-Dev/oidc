/// The default work a hook wraps, mapping a request to a response.
///
/// For example, the token hook receives the function that posts the request to
/// the token endpoint. An execution hook can call it, skip it, or call it with
/// a different request.
typedef OidcHookExecution<TRequest, TResponse> =
    Future<TResponse> Function(TRequest request);

/// A hook that can replace or wrap the default execution of a request.
///
/// {@category Hooks}
mixin OidcExecutionHookMixin<TRequest, TResponse> {
  /// Runs the request and returns the response.
  ///
  /// Call [defaultExecution] to run the built-in behavior, with the original
  /// or a changed [request], and return or adjust its result. An
  /// implementation may also skip [defaultExecution] and produce the response
  /// itself.
  Future<TResponse> modifyExecution(
    TRequest request,
    OidcHookExecution<TRequest, TResponse> defaultExecution,
  );
}
