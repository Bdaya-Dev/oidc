import 'package:mason_logger/mason_logger.dart' show ExitCode;
import 'package:oidc_cli/src/commands/oidc_base_command.dart';
import 'package:oidc_cli/src/error_report.dart';

/// Logs out and clears the stored session.
class LogoutCommand extends OidcBaseCommand {
  /// Creates a [LogoutCommand].
  LogoutCommand({super.logger});

  @override
  final String name = 'logout';
  @override
  final String description = 'Log out and clear stored session.';

  @override
  Future<int> run() async {
    final store = await getStore();
    final manager = await getManager(store: store);

    // What kept the provider from being told, if anything did.
    Exception? remoteError;
    StackTrace? remoteStackTrace;
    if (manager != null) {
      try {
        await manager.init();
        // Favored over full logout: revoke tokens.
        // We use forgetUser: false because we will do a more thorough cleanup manually.
        logger.info('Revoking refresh token...');
        await manager.revokeRefreshToken(forgetUser: false);
        logger.info('Revoking access token...');
        await manager.revokeAccessToken(forgetUser: false);

        await manager.forgetUser();
      } on Exception catch (e, stackTrace) {
        remoteError = e;
        remoteStackTrace = stackTrace;
      } finally {
        await manager.dispose();
      }
    }

    final verbose = globalResults?['verbose'] == true;
    // Removed here as well: the manager may have failed before it got to it,
    // and a failed write must not pass for a removed session.
    try {
      await store.removeSession();
    } on Exception catch (e, stackTrace) {
      reportError(
        logger,
        'The stored session could not be removed, so you are still logged in '
        'on this machine',
        e,
        stackTrace,
        verbose: verbose,
      );
      return ExitCode.ioError.code;
    }

    if (remoteError != null) {
      return reportError(
        logger,
        'Removed the stored session, but the session at the provider may '
        'still be open',
        remoteError,
        remoteStackTrace!,
        verbose: verbose,
      );
    }
    logger.success('Logged out successfully.');
    return ExitCode.success.code;
  }
}
