# CI

## Where the Apple jobs run

`ios` and `macos` run on a hosted image or on the maintainers' self-hosted Mac.
`darwin-coordinator` needs no Apple runner: it runs on Linux.

| Run | `ios` | `macos` |
| --- | --- | --- |
| Merge queue, every PR from a branch of this repo | hosted first, Mac as backup | hosted first, Mac as backup |
| The same, changing the native macOS sign-in path | hosted first, Mac as backup | hosted |
| Merge queue holding a fork or Dependabot PR | hosted | hosted |
| PR from a branch of this repo labelled `ci:self-hosted-mac` | self-hosted | self-hosted |
| Any other PR, pushes, manual runs | hosted | hosted |

`tool/ci/apple_runner.py` decides who may use the Mac, in the `apple-runner` job
and again inside each dispatched run. It is as sensitive as the workflows.

### The merge queue's race

In the queue, `ios-queue` and `macos-queue` run `tool/ci/apple_queue.py`. It
dispatches `ios_integration.yaml` or `macos_integration.yaml` on a hosted Mac.
If that run has not started after 20 minutes and the group may use the Mac, it
dispatches a second copy there. The copy that starts first decides the result
and the other is cancelled. A test that ran and failed stays failed. A Mac that
is offline never starts its copy, and one that refuses it (the disk floor) is
ignored, so both cases stay on the hosted copy.

The repository variable `OIDC_APPLE_HOSTED_WAIT_MINUTES` changes the 20 minutes;
an empty or invalid value means 20. Each waiter logs one JSON line, also in the
job summary, with how long the hosted copy waited, which copy won and why.

A dispatched run takes a `runner` choice, never a runner label. Its guard grants
`self-hosted` only to a `gh-readonly-queue/main/*` ref whose group `main`'s copy
of `apple_runner.py` allows. The workflow file itself comes from the queue ref,
and anyone who can push a branch can already target the runner, so **approving a
PR into the merge queue is the real gate**: read its changes to
`.github/workflows/` and `tool/ci/` first, as before approving a fork's workflow
run. The waiter holds `actions: write`, to dispatch and cancel runs.

## Which run proves native macOS sign-in

Only a hosted `macos` job runs `ASWebAuthenticationSession`. On the self-hosted
Mac the job signs in over loopback with a headless Chrome, because the Mac's
default browser is a personal one and the native sheet times out on a locked
screen. A green self-hosted `macos` job says nothing about the native sheet.

So a merge group keeps `macos` hosted when it changes a path in
`NATIVE_MACOS_PATHS` (`tool/ci/apple_runner.py`): `oidc_darwin`,
`oidc_platform_interface`, the platform options in `oidc_core`, the example's
`macos` project, `app_state.dart` and `pages/auth.dart`, the conformance harness
and test helpers, or `macos_integration.yaml`. Add to that list any new code the
native sheet depends on. `test_apple_runner.py` fails when a Dart file names
something macOS-specific and is neither listed nor excluded there with a
reason. A labelled PR runs loopback whatever it changes;
the merge queue still runs the native sheet before it merges.

The `ios` job uses the native sheet on the simulator on either runner.

`tool/ci/apple_runner.py` is as sensitive as the workflows: an edit to it can
send a run to the Mac. Check it before approving a fork's workflow run or adding
a PR to the merge queue.

## Forcing the queue's runner

Set the repository variable `OIDC_QUEUE_APPLE_RUNNER` to force it without a PR:

```sh
gh variable set OIDC_QUEUE_APPLE_RUNNER --body hosted
```

`hosted` never uses the Mac. `self-hosted` sends an eligible group straight to
the Mac, and the job waits there if the Mac is offline. Delete the variable to
go back to the race. A queued run keeps the value it started with: cancel it and
add the PR to the queue again. The variable doesn't affect labelled PRs; remove
the label from those.

