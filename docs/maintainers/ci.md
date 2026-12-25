# CI

## Where the Apple jobs run

`darwin-coordinator`, `ios` and `macos` run on a hosted image or on the
maintainers' self-hosted Mac. `tool/ci/apple_runner.py` decides, in the
`apple-runner` job.

| Run | Runner |
| --- | --- |
| Merge queue, every PR in the group from a branch of this repo | self-hosted |
| Merge queue holding a fork or Dependabot PR | hosted |
| PR from a branch of this repo labelled `ci:self-hosted-mac` | self-hosted |
| Any other PR, pushes, manual runs | hosted |

`tool/ci/apple_runner.py` is as sensitive as the workflows: an edit to it can
send a run to the Mac. Check it before approving a fork's workflow run or adding
a PR to the merge queue.

## When the Mac is offline

A job waiting for an offline runner stalls the merge queue. Send the queue's
Apple jobs to hosted runners without a PR by setting the repository variable
`OIDC_QUEUE_APPLE_RUNNER`:

```sh
gh variable set OIDC_QUEUE_APPLE_RUNNER --body hosted
```

Set it to `self-hosted`, or delete it, to go back. A run already queued keeps
its runner: cancel it and add the PR to the queue again. The variable doesn't
affect labelled PRs; remove the label from those.
