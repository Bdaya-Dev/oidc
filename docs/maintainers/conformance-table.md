# Refreshing the conformance table

`docs/oidc-conformance.md` and the table in `packages/oidc/README.md` show per-plan results from the OpenID conformance suite, and the paragraph in `README.md` and `docs/index.md` sums them up. Refresh all four before you tag a release, so the README published to pub.dev describes the code it ships with.

1. Pick a fully green run of the Test and Code Coverage workflow on `main`: `gh run list --branch main --workflow "Test and Code Coverage"`.
2. List its jobs with `gh run view <run-id> --json jobs`, and read verdicts with `gh api repos/Bdaya-Dev/oidc/actions/jobs/<job-id>/logs | grep -a "Suite verdict for"`, grouped by the preceding `Running OIDC conformance plan:` line.
3. Android logs hold only Patrol pass and fail lines, and the iOS shards split the plans between light and heavy, so take per-module counts from the desktop, macOS and web jobs.
4. Only 0.12.0 may be called certified or carry the certification mark (OpenID Foundation trademark policy, section 3).
