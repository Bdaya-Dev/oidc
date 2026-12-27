import 'oidc_execution_hook_mixin.dart';
import 'oidc_hook_mixin.dart';

/// Base class for hooks that implement all three stages: request, execution
/// and response.
///
/// See `OidcHook` for a ready-made implementation built from callbacks.
///
/// {@category Hooks}
abstract class OidcHookBase<TRequest, TResponse>
    with
        OidcHookMixin<TRequest, TResponse>,
        OidcRequestModifierHookMixin<TRequest, TResponse>,
        OidcResponseModifierHookMixin<TRequest, TResponse>,
        OidcExecutionHookMixin<TRequest, TResponse> {}
