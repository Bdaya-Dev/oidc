import 'dart:async';

import 'package:flutter/material.dart';
import 'package:oidc/oidc.dart';

/// Says that a sign-in came back by redirect and failed.
///
/// No login call is waiting for such a sign-in, because the page was loaded
/// again (`samePage` on the web) or Android closed the app meanwhile. So
/// `init()` finishes it, and doesn't throw when it fails.
class FailedSignInNotice extends StatefulWidget {
  const FailedSignInNotice({required this.manager, super.key});

  final OidcUserManager manager;

  @override
  State<FailedSignInNotice> createState() => _FailedSignInNoticeState();
}

class _FailedSignInNoticeState extends State<FailedSignInNotice> {
  final _subscriptions = <StreamSubscription<Object?>>[];

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(FailedSignInNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.manager != widget.manager) {
      _cancel();
      _listen();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _listen() {
    _subscriptions.addAll([
      // On Android the user can come back from the browser after init().
      widget.manager
          .events()
          .where((event) => event is OidcRedirectSignInFailedEvent)
          .listen(_rebuild),
      // The failure is gone once somebody signs in or out.
      widget.manager.userChanges().listen(_rebuild),
    ]);
  }

  void _cancel() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  void _rebuild(Object? _) => setState(() {});

  @override
  Widget build(BuildContext context) {
    final failure = widget.manager.failedRedirectSignIn;
    if (failure == null) {
      return const SizedBox.shrink();
    }
    final user = widget.manager.currentUser;
    return ListTile(
      leading: const Icon(Icons.error_outline),
      title: Text(describeFailedSignIn(failure)),
      // After a failed switch to another account, the earlier user is back.
      subtitle: user == null
          ? null
          : Text('You are still signed in as ${user.uid}.'),
    );
  }
}

/// What to tell the user about [failure].
String describeFailedSignIn(OidcRedirectSignInFailedEvent failure) {
  if (failure.isTemporary) {
    return 'The sign-in could not be finished. Please try again.';
  }
  return switch (failure.oauthErrorCode) {
    // The provider sends the same code for a Cancel and for a refusal.
    'access_denied' => 'You cancelled the sign-in, or you have no access.',
    final code? => 'The sign-in failed ($code).',
    null => 'The sign-in failed.',
  };
}
