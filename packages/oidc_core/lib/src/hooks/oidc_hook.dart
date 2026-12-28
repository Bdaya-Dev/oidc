import 'oidc_execution_hook_mixin.dart';
import 'oidc_hook_base.dart';

/// A hook built from optional callbacks.
///
/// Each callback is independent. A missing [modifyRequestFunction] passes the
/// request through, a missing [modifyExecutionFunction] runs the default
/// execution, and a missing [modifyResponseFunction] passes the response
/// through. Hooks run in this order: request, execution, response.
///
/// Assign hooks to `OidcUserManagerHooks` and pass them to the manager through
/// its settings:
///
/// ```dart
/// final hooks = OidcUserManagerHooks(
///   token: OidcHook<OidcTokenHookRequest, OidcTokenResponse>(
///     modifyRequest: (request) async {
///       request.headers = {...?request.headers, 'x-trace-id': 'abc'};
///       return request;
///     },
///     modifyResponse: (response) async {
///       print('Token endpoint answered: ${response.src}');
///       return response;
///     },
///   ),
/// );
/// ```
///
/// {@category Hooks}
class OidcHook<TRequest, TResponse> extends OidcHookBase<TRequest, TResponse> {
  /// Creates a hook from optional [modifyRequest], [modifyExecution] and
  /// [modifyResponse] callbacks.
  OidcHook({
    Future<TRequest> Function(TRequest request)? modifyRequest,
    Future<TResponse> Function(
      TRequest response,
      OidcHookExecution<TRequest, TResponse> defaultExecution,
    )?
    modifyExecution,
    Future<TResponse> Function(TResponse response)? modifyResponse,
  }) : modifyRequestFunction = modifyRequest,
       modifyExecutionFunction = modifyExecution,
       modifyResponseFunction = modifyResponse;

  /// The callback that [modifyRequest] delegates to, or null to pass the
  /// request through unchanged.
  Future<TRequest> Function(TRequest request)? modifyRequestFunction;

  /// The callback that [modifyExecution] delegates to, or null to run the
  /// default execution.
  Future<TResponse> Function(
    TRequest response,
    OidcHookExecution<TRequest, TResponse> defaultExecution,
  )?
  modifyExecutionFunction;

  /// The callback that [modifyResponse] delegates to, or null to pass the
  /// response through unchanged.
  Future<TResponse> Function(TResponse response)? modifyResponseFunction;

  @override
  Future<TResponse> modifyExecution(
    TRequest request,
    OidcHookExecution<TRequest, TResponse> defaultExecution,
  ) {
    final modifyExecutionFunction = this.modifyExecutionFunction;
    if (modifyExecutionFunction != null) {
      return modifyExecutionFunction(request, defaultExecution);
    }
    return defaultExecution(request);
  }

  @override
  Future<TRequest> modifyRequest(TRequest request) {
    final modifyRequestFunction = this.modifyRequestFunction;
    if (modifyRequestFunction != null) {
      return modifyRequestFunction(request);
    }
    return Future.value(request);
  }

  @override
  Future<TResponse> modifyResponse(TResponse response) {
    final modifyResponseFunction = this.modifyResponseFunction;
    if (modifyResponseFunction != null) {
      return modifyResponseFunction(response);
    }
    return Future.value(response);
  }
}
