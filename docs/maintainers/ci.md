# CI

## Which device tests run

The `changes` job in `tests.yaml` picks the device (E2E) jobs, in five groups.
The rules are in `tool/ci/job_select.py`.

| Group | Jobs |
| --- | --- |
| `android` | `android` |
| `apple` | `ios`, `macos`, `darwin-coordinator` |
| `linux` | `linux` |
| `windows` | `windows` |
| `web` | `web` |

A pull request runs a group only when it changes that platform's own code or
its test setup. The merge queue also runs every group that the change reaches
through shared Dart code, so those tests still run before the merge.

| The pull request changes | Device jobs on the pull request | In the merge queue |
| --- | --- | --- |
| `lib/` of a shared package, for example `oidc_core` or `x509_plus` | none | every platform built from it |
| A platform package's `lib/`, native code or `pubspec.yaml` | that platform | the same, or more |
| A platform folder of the example app | that platform | that platform |
| The E2E tests, their helpers or the example app | all | all |
| A workflow or `tool/ci` file that runs device jobs | the jobs it runs | the same |
| Another pubspec or lockfile | all | all |
| A path no rule knows | all | all |
| Only docs or comments | none | none |

A platform package is a federated implementation (its `pubspec.yaml` names its
platforms) or one listed in `PLATFORM_PACKAGES` in `job_select.py`. Add a new
package that holds code for one platform to that list. Otherwise it counts as
shared.

To run every device job on a pull request, add the `ci:device-tests` label:

```sh
gh pr edit <number> --add-label ci:device-tests
```

Adding the label starts a full run, and later pushes stay full while the label
is there.

Unit, analyze, wasm and browser unit jobs don't depend on these groups. Pushes
to `main`, nightly runs, manual runs and release tags don't use the pull
request rule. The job summary of `changes` names the device jobs a pull request
left to the queue. `ci-gate` accepts those skips and still fails when a
selected job fails or doesn't run. One exception: see
[A pull request job that got no hosted Mac](#a-pull-request-job-that-got-no-hosted-mac).

The queue is the only run of those tests before the merge. Don't merge around
it.

## Pushes to main

The merge queue lands the commit it tested. When a merge group run passed for
exactly that commit with `ci-gate` green, the push to `main` runs only the jobs
that decide what to run and `ci-gate`: no unit jobs, no device jobs and no
coverage upload, because the queue run already sent Codecov the coverage of that
commit. If there is no such run, or GitHub can't be asked, everything runs. The
nightly always runs everything, and it saves the pub cache when a pubspec
changed.

## The CocoaPods build

The last steps of `macos` build the example for the iOS simulator and for macOS
with Swift Package Manager off, and check that `oidc_darwin` came from its
podspec. They run when the podspec, the plugin's native sources or
`Package.swift`, its `pubspec.yaml`, the example's `pubspec.yaml`, Podfiles or
Xcode projects, the check or `macos_integration.yaml` changed, and on every
nightly and other full run (`tool/ci/job_select.py`).

## iOS 27

The `ios` job runs on the `macos-26` image, which has no iOS 27 simulator. The
nightly's `ios-27` job runs the tests of the sign-in sheet
(`patrol_test/chain_503_test.dart`) on GitHub's `xcode-27` image, without a
conformance plan. A failure there fails the nightly. To run it on a branch:

```sh
gh workflow run ios_integration.yaml --ref <branch> -f runner=hosted -f shard=ios27
```

The image is fixed in the workflow, so this job never uses the self-hosted Mac.

## The lowest allowed versions

The `lower_bounds` job (`tool/ci/check_lower_bounds.py`) copies each published
package out of the workspace, pins its direct dependencies to the lowest
versions its pubspec allows, then analyzes and compiles it. It works on pull
requests that change the `pubspec.yaml`, `lib/` or `bin/` of a published
package. Our own packages come from the pull request's code, except on the
release pull request, which takes them from pub.dev at their lowest allowed
version (unpublished versions come from the pull request). A failure means a
constraint is too low: raise it.

A bound that no resolution can reach is named in the job's log.

Transitive dependencies are not taken down. A too-low bound in another
package's pubspec is not one we can repair.

## Where the Apple jobs run

`ios` and `macos` run on a hosted image or on the maintainers' self-hosted Mac.
`darwin-coordinator` needs no Apple runner: it runs on Linux.

| Run | `ios` | `macos` |
| --- | --- | --- |
| Merge queue, every PR from a branch of this repo | hosted first, Mac as backup | hosted first, Mac as backup |
| The same, changing the native macOS sign-in path or the token storage | hosted first, Mac as backup | hosted |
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

GitHub ends a hosted job that no hosted Mac took, 18 to 38 minutes after
creating it in the jobs measured, and the waiter dispatches it again. An eligible group gets its Mac copy at the first
give-up if it has none, and the second give-up fails it unless the Mac copy is
running; a copy still waiting is cancelled, so an offline Mac does not hold the
queue. A group that may not use the Mac has no other way to run, so the waiter
tries a hosted Mac 5 times (`HOSTED_ONLY_TRIES`), within its 345 minutes.

One limit: the waiter stops after 345 minutes, so a job that started very late
is cancelled and fails the group even while its tests are running.

Two more limits. A Mac job still waiting in the runner's job-started hook (up to
an hour, for another repository's job) counts as waiting, so the second give-up
cancels it. Failed reads and cancels are retried, but a dispatch never is,
because a lost reply could leave a second run behind: if the hosted dispatch
fails, the group fails.

The repository variable `OIDC_APPLE_HOSTED_WAIT_MINUTES` changes the 20 minutes;
an empty or invalid value means 20. Each waiter logs one JSON line, also in the
job summary, with how long the hosted copy waited, how many hosted copies it
dispatched, which copy won and why.

The waiter holds `actions: write`, to dispatch and cancel runs. GitHub grants
that for the whole repository, release workflows included, so what the waiter
runs is reviewed like any other change to CI.

### A pull request job that got no hosted Mac

On a pull request, `ci-gate` passes with a warning when an `ios` or `macos` job
never got a hosted Mac. The merge queue runs both again before anything reaches
`main`. `tool/ci/ci_gate.sh` reads the run attempt's job records from the API,
and every record of that job which did not succeed or skip must show all of:

* concluded `cancelled`;
* no runner and no steps;
* no failure annotation other than "The job was not acquired by Runner of type
  hosted even after multiple attempts".

A matrix leg that ran and failed, a job somebody cancelled, or a record that
cannot be read fails the gate. `upload-coverage` needs those jobs, so it is
skipped on such a run and the run sends no coverage to Codecov. Merge queue,
push, nightly and manual runs do not have this exception. The `ci-gate` job
holds `actions: read` and `checks: read` for it.

## Dispatched runs

`macos_integration.yaml` and `ios_integration.yaml` can be dispatched. A
dispatched run takes a `runner` choice, never a runner label. Its `guard` job
grants `self-hosted` only when all of these hold:

* the ref is under `gh-readonly-queue/main/`;
* its commit is the head of an entry that is in `main`'s merge queue now, as the
  queue itself reports it, so a branch that only looks like a queue ref is
  refused;
* `main`'s copy of `tool/ci/apple_runner.py` allows the group.

"Re-run failed jobs" keeps the `guard` job's earlier answer. So the Mac job's
first step asks the queue again, and stops if the commit is no longer a live
entry or `OIDC_QUEUE_APPLE_RUNNER` has since been set to `hosted`. To move such
a run to a hosted Mac, re-run all jobs. The check is made once, as the job
starts: an entry that leaves the queue, or a variable set, after that does not
stop a running job; cancel the run.

### Who can put a job on the self-hosted Mac

| Way | Who | Guard |
| --- | --- | --- |
| Push a branch with a workflow that names the runner | write access | none; the runner accepts any workflow of this repo |
| Label a same-repo PR `ci:self-hosted-mac` | triage access and up | `apple_runner.py` |
| Add a PR to the merge queue | write access | `apple_runner.py`, and the maintainer's review |
| Dispatch one of the two workflows | write access, or a workflow token with `actions: write` | the three conditions above |

Dispatching adds no person: it only runs a group that is already in the queue.
The workflow file comes from the dispatched ref, so **approving a PR into the
merge queue is the real gate**: read its changes to `.github/workflows/` and
`tool/ci/` first, as before approving a fork's workflow run.

## Which run proves native macOS sign-in and the keychain

Only a hosted `macos` job runs `ASWebAuthenticationSession`. On the self-hosted
Mac the job signs in over loopback with a headless Chrome, because the Mac's
default browser is a personal one and the native sheet times out on a locked
screen. A green self-hosted `macos` job says nothing about the native sheet.

It says nothing about the keychain either. The example keeps its tokens in the
login keychain on macOS, and on the self-hosted Mac that one is personal too, so
the workflow builds the example with `EXAMPLE_STORE=memory` there. The job
summary says so.

So a merge group keeps `macos` hosted when it changes a path in
`NATIVE_MACOS_PATHS` (`tool/ci/apple_runner.py`): `oidc_darwin`,
`oidc_platform_interface`, `oidc_default_store`, the platform options in
`oidc_core`, the example's `macos` project, `app_state.dart`,
`example_store.dart`, `host_os_io.dart` and `pages/auth.dart`, the conformance
harness and test helpers, or `macos_integration.yaml`. In those folders, a
`*.md`, a `LICENSE` and a package's `test/` or `example/` don't count (not the
`oidc` example's): neither the sheet nor the store is built from them. A
`pubspec.yaml`, `Package.swift`, a podspec and lock files do count. Add to that
list any new code the native sheet or the keychain depends on.
`test_apple_runner.py` fails when a Dart file names something macOS-specific and
is neither listed nor excluded there with a reason. A labelled PR runs loopback
and the memory store whatever it changes; when the change counts as above, the
merge queue still runs the native sheet and the keychain before it merges.

The `ios` job uses the native sheet on the simulator on either runner.

A nightly Apple job that no hosted Mac took is run again by the nightly report
(`tool/ci/nightly_issue.py`), up to 5 tries of the run. A job that ran and failed
is not. After the last try the tracking issue says "macOS not tested: no
machine".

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

