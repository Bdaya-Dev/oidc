import 'package:oidc_core/src/hooks/oidc_hook_mixin.dart';

import 'oidc_execution_hook_mixin.dart';

/// Runs [defaultExecution] for [request] through [hook].
///
/// When [hook] is null this calls [defaultExecution]. Otherwise the
/// stages run in this order, each only if [hook] implements it:
///
/// 1. [OidcRequestModifierHookMixin.modifyRequest] replaces the request.
/// 2. [OidcExecutionHookMixin.modifyExecution] runs with the modified request
///    and [defaultExecution]. Without it, [defaultExecution] runs directly.
/// 3. [OidcResponseModifierHookMixin.modifyResponse] replaces the response.
///
/// Returns the final response. Errors thrown by a stage propagate to the
/// caller.
Future<TResponse> oidcExecuteHook<TRequest, TResponse>({
  required TRequest request,
  required OidcHookExecution<TRequest, TResponse> defaultExecution,
  required OidcHookMixin<TRequest, TResponse>? hook,
}) async {
  var effectiveRequest = request;
  if (hook == null) {
    // If no hook is provided, execute the default execution directly.
    // This is a fallback to ensure that the request can still be processed.
    return defaultExecution(request);
  }
  if (hook
      case final OidcRequestModifierHookMixin<TRequest, TResponse>
          hookModifyRequest) {
    effectiveRequest = await hookModifyRequest.modifyRequest(
      effectiveRequest,
    );
  }
  TResponse response;
  if (hook case final OidcExecutionHookMixin<TRequest, TResponse> hookExecute) {
    response = await hookExecute.modifyExecution(
      effectiveRequest,
      defaultExecution,
    );
  } else {
    response = await defaultExecution(effectiveRequest);
  }
  if (hook
      case final OidcResponseModifierHookMixin<TRequest, TResponse>
          hookModifyResponse) {
    response = await hookModifyResponse.modifyResponse(response);
  }
  return response;
}

/// Adds [execute] to a nullable hook, so call sites need no null check.
///
/// {@category Hooks}
extension OidcHookExtensions<TRequest, TResponse>
    on OidcHookMixin<TRequest, TResponse>? {
  /// Runs [defaultExecution] for [request] through this hook, or runs it
  /// directly when this hook is null.
  ///
  /// See [oidcExecuteHook] for the order of the stages.
  Future<TResponse> execute({
    required TRequest request,
    required OidcHookExecution<TRequest, TResponse> defaultExecution,
  }) async {
    return oidcExecuteHook<TRequest, TResponse>(
      request: request,
      defaultExecution: defaultExecution,
      hook: this,
    );
  }
}
