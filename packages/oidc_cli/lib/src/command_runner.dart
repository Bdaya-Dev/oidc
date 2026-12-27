import 'dart:io' show stdout;

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:cli_completion/cli_completion.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:oidc_cli/src/commands/commands.dart';
import 'package:oidc_cli/src/error_report.dart';
import 'package:oidc_cli/src/logger_status.dart';
import 'package:oidc_cli/src/version.dart';
import 'package:pub_updater/pub_updater.dart';

/// The name of the executable invoked on the command line.
const executableName = 'oidc';

/// The pub package name for this CLI.
const packageName = 'oidc_cli';

/// A short description shown in `--help` output.
const description = 'A small provider-agnostic CLI for OpenID Connect (OIDC).';

/// {@template oidc_cli_command_runner}
/// A [CommandRunner] for the CLI.
///
/// ```bash
/// $ oidc --version
/// ```
/// {@endtemplate}
class OidcCliCommandRunner extends CompletionCommandRunner<int> {
  /// {@macro oidc_cli_command_runner}
  OidcCliCommandRunner({
    Logger? logger,
    PubUpdater? pubUpdater,
    bool Function()? hasTerminal,
  }) : _hasTerminal = hasTerminal ?? (() => stdout.hasTerminal),
       _logger = logger ?? Logger(),
       _pubUpdater = pubUpdater ?? PubUpdater(),
       super(executableName, description) {
    // Add root options and flags
    argParser
      ..addFlag(
        'version',
        abbr: 'v',
        negatable: false,
        help: 'Print the current version.',
      )
      ..addFlag(
        'verbose',
        help: 'Noisy logging, including all shell commands executed.',
      )
      ..addOption(
        'store',
        help:
            'Override the path to the local JSON store file (default: ~/.oidc_cli/store.json). You can also set OIDC_CLI_STORE.',
      );

    // Add sub commands
    addCommand(UpdateCommand(logger: _logger, pubUpdater: _pubUpdater));
    addCommand(LoginCommand(logger: _logger));
    addCommand(DiscoveryCommand(logger: _logger));
    addCommand(DartProxyCommand(logger: _logger));
    addCommand(FlutterProxyCommand(logger: _logger));
    addCommand(LogoutCommand(logger: _logger));
    addCommand(TokenCommand(logger: _logger));
    addCommand(StatusCommand(logger: _logger));
    addCommand(StorePathCommand(logger: _logger));
  }

  @override
  void printUsage() => _logger.info(usage);

  final Logger _logger;
  final PubUpdater _pubUpdater;
  final bool Function() _hasTerminal;

  @override
  Future<int> run(Iterable<String> args) async {
    ArgResults? results;
    try {
      final topLevelResults = results = parse(args);
      if (topLevelResults['verbose'] == true) {
        _logger.level = Level.verbose;
      }
      return await runCommand(topLevelResults) ?? ExitCode.success.code;
    } on FormatException catch (e, stackTrace) {
      // On format errors, show the commands error message, root usage and
      // exit with an error code
      _logger.err(e.message);
      if (results?['verbose'] == true) {
        _logger.err('$stackTrace');
      }
      _logger
        ..status('')
        ..status(usage);
      return ExitCode.usage.code;
    } on UsageException catch (e) {
      // On usage errors, show the commands usage message and
      // exit with an error code
      _logger
        ..err(e.message)
        ..status('')
        ..status(e.usage);
      return ExitCode.usage.code;
    } on Exception catch (e, stackTrace) {
      // Whatever a command did not handle itself: a request that failed, a
      // store that cannot be read.
      final names = [executableName];
      for (var c = results?.command; c != null; c = c.command) {
        names.add(c.name!);
      }
      return reportError(
        _logger,
        '`${names.join(' ')}` failed',
        e,
        stackTrace,
        verbose: results?['verbose'] == true,
      );
    }
  }

  @override
  Future<int?> runCommand(ArgResults topLevelResults) async {
    // Fast track completion command
    if (topLevelResults.command?.name == 'completion') {
      await super.runCommand(topLevelResults);
      return ExitCode.success.code;
    }

    // --verbose argument dump. On stderr, so it never mixes with a command's
    // result on stdout. Gated on the flag (which is also what raises the
    // level to verbose in run()).
    if (topLevelResults['verbose'] == true) {
      _logger
        ..status('Argument information:')
        ..status('  Top level options:');
      for (final option in topLevelResults.options) {
        if (topLevelResults.wasParsed(option)) {
          _logger.status('  - $option: ${topLevelResults[option]}');
        }
      }
      if (topLevelResults.command != null) {
        final commandResult = topLevelResults.command!;
        _logger
          ..status('  Command: ${commandResult.name}')
          ..status('    Command options:');
        for (final option in commandResult.options) {
          if (commandResult.wasParsed(option)) {
            _logger.status('    - $option: ${commandResult[option]}');
          }
        }
      }
    }

    // Run the command or show version
    final int? exitCode;
    if (topLevelResults['version'] == true) {
      _logger.info(packageVersion);
      exitCode = ExitCode.success.code;
    } else {
      exitCode = await super.runCommand(topLevelResults);
    }

    // Check for updates
    if (_hasTerminal() &&
        topLevelResults.command?.name != UpdateCommand.commandName) {
      await _checkForUpdates();
    }

    return exitCode;
  }

  /// Checks if the current version (set by the build runner on the
  /// version.dart file) is the most recent one. If not, show a prompt to the
  /// user.
  Future<void> _checkForUpdates() async {
    try {
      final latestVersion = await _pubUpdater.getLatestVersion(packageName);
      final isUpToDate = packageVersion == latestVersion;
      if (!isUpToDate) {
        // stderr: this runs after the command, whose stdout may be its result.
        _logger
          ..status('')
          ..status('''
${lightYellow.wrap('Update available!')} ${lightCyan.wrap(packageVersion)} \u2192 ${lightCyan.wrap(latestVersion)}
Run ${lightCyan.wrap('$executableName update')} to update''');
      }
    } on Exception catch (_) {
      _logger.err('Failed to check for updates.');
    }
  }
}
