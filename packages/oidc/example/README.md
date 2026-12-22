# oidc_example

Demonstrates how to use the oidc plugin.

## Several managers on one desktop loopback port

On Windows and Linux (and macOS in loopback mode) the redirect is a local
listener, and an OP that only allows one registered redirect URI forces every
manager onto the same fixed port. That works: managers sharing a port share one
listener, and each sign-in is matched to the manager that started it by its
`state`.

1. Run the example on Linux or Windows. macOS only uses the loopback listener
   with `OidcAppleNavigationMode.loopbackSystemBrowser`, which this app doesn't
   set; the E2E suite does.
2. Open the managers page and add two managers (**Add manager**), each with its
   own client and the same redirect URI, for example `http://localhost:22434/cb`.
3. Start a sign-in on both without finishing the first. Complete them in any
   order; each returns to its own manager.
4. Leave a browser tab from an abandoned attempt open and complete another
   sign-in. A stale tab shows "This sign-in has expired" while two or more
   sign-ins are waiting, and the others carry on. When only one sign-in is
   waiting, the stale tab's redirect goes to it and that sign-in fails at once
   with "Didn't receive correct state value". Set `flowTimeoutSeconds` so an
   abandoned attempt ends by itself.

The conformance suite runs this against a real OP on linux and windows
(`patrol_test/desktop_shared_port_test.dart`) and on macOS in
`loopbackSystemBrowser` mode (`integration_test/desktop_shared_port_test.dart`):
back-to-back, concurrent, and a retry after an abandoned flow.
