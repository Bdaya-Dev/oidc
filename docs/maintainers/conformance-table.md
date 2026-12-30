# Refreshing the conformance table

`docs/oidc-conformance.md` and the table in `packages/oidc/README.md` show per-plan results from the OpenID conformance suite, and the paragraph in `README.md` and `docs/index.md` sums them up. Refresh all four before you tag a release, so the README published to pub.dev describes the code it ships with.

The current numbers come from [run 52161960941](https://github.com/Bdaya-Dev/oidc/actions/runs/52161960941), a merge queue run. Change this link when you refresh them.

1. Pick a fully green run of the Test and Code Coverage workflow in which every conformance job ran. Pull request and merge queue runs skip the platforms a change can't affect, and a push to `main` usually skips them all because the merge queue already ran the commit. Nightly runs and manual runs run everything. For `main`, list the nightly runs with `gh run list --workflow "Test and Code Coverage" --event schedule --branch main --status success`. For a maintenance release, start a run with `gh workflow run "Test and Code Coverage" --ref <branch>` and wait for it to pass.
2. List the run's jobs with `gh run view <run-id> --json jobs`. For each conformance job, print the plan headers and the verdicts with `gh api repos/Bdaya-Dev/oidc/actions/jobs/<job-id>/logs | grep -a -E "Running OIDC conformance plan:|Suite verdict for"`. A verdict belongs to the plan named in the nearest header above it.
3. Count the verdicts per plan in the Linux, Windows, macOS and web jobs. Where a plan runs on more than one of them, the counts should match. The mobile logs show less, so check them this way:
    - iOS logs have verdict lines but no plan headers, and the plans are split across two shards. The light shard's totals should equal Basic plus Config (its other plans skip on iOS), and the heavy shard's should equal Implicit plus Hybrid.
    - Android logs show only Patrol's pass or fail line for each plan, and a plan the harness skips on Android still prints a pass line. Check the four plans Android runs: Basic, Config, Implicit and Hybrid.

    If a mobile check doesn't hold, fix the sentence under the table in `docs/oidc-conformance.md` that says which platforms report matching verdicts.

4. Only 0.12.0 may be called certified or carry the certification mark. Section 3(d) of the [OpenID Certification Terms and Conditions](https://openid.net/wordpress-content/uploads/2015/03/OpenID-Certification-Terms-and-Conditions.pdf) allows those uses for the deployment and version that were certified, and section 3(e) forbids implying that the OpenID Foundation endorses the project.
