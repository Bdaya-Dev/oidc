# oidc_example

Demonstrates how to use the oidc plugin.

## Several managers on one desktop loopback port

On Windows and Linux (and macOS in loopback mode) the redirect is a local
listener, and an OP that only allows one registered redirect URI forces every
manager onto the same fixed port. That works: managers sharing a port share one
listener, and each sign-in is matched to the manager that started it by its
`state`.

1. Run the example on desktop.
2. Open the managers page and add two managers (**Add manager**), each with its
   own client and the same redirect URI, for example `http://localhost:22434/cb`.
3. Start a sign-in on both without finishing the first. Complete them in any
   order; each returns to its own manager. A browser tab left over from an
   abandoned attempt shows "This sign-in has expired" and does not disturb the
   others.

The conformance suite runs this against a real OP on linux and windows
(`patrol_test/desktop_shared_port_test.dart`): back-to-back, concurrent, and a
retry after an abandoned flow.
