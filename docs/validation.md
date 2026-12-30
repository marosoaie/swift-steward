# Validating Steward

<a id="the-maintainers-private-app"></a>

<a id="findings"></a>

## At a glance

Use the [quickstart](quickstart.md) for a local run and the comparisons
below to interpret CI output. The [original validation evidence](https://github.com/marosoaie/swift-steward/blob/9a9476d2852bb8df1901c343e9499c2f486bd22c/docs/validation.md)
includes the per-run results and reproduction details. The counts
below describe 24 pull requests checked by November 2, 2026, before
the changes described in B4 and B5. The private app and a separate
fork posting test were skipped. The fork section describes current
behavior.

## steward-playground

Seven pull requests exercised 14 runs with Python diagnostics converted
to SonarQube responses. Every located finding matched a changed line.

## Clean installs

Run `steward --version` and check the version against the intended release.

## How each run was checked

- Compare the log, job summary and pull request against the changed
  lines at the head that ran. Enable rename detection when diffing from
  the merge base to avoid counting unchanged lines as new.
- A reopened pull request can reuse the previous test merge commit.
  A push or rebase refreshes it.
- Sign in to read the job summary or open the Summary group in the log.
- The sample runs showed at most ten GitHub annotations per type per
  step. Check the summary for additional findings and the log if the
  summary was truncated. The annotations endpoint
  (`GET /repos/{owner}/{repo}/check-runs/{id}/annotations`) can include
  GitHub's own annotations on `.github`.
- If posting fails with a read-only token on a same-repository run,
  check `pull-requests: write`. Look for findings in the job summary
  and annotations. Fork runs skip posting.

## NetNewsWire

Steward ran 38 times across 16 pull requests. Counting only the final
run of each pull request, all 406 findings appeared on the expected lines.
Steward now [reports errors off changed lines](#b4-a-broken-build-whose-errors-arent-on-changed-lines).
Keep the build step's exit status too. A failed build can leave no
parseable error in the log.

## CocoaLumberjack: a cold read

A port of a Dangerfile produced its expected size warning on the first
run and omitted all seven SwiftLint diagnostics outside the change.
See the [migration guide](migrating-from-danger-swift.md) and
[test rules against fixtures](rule-tests.md) to check expected findings.

## A pull request from a fork

Read the log and job summary. Steward skips posting to fork pull requests.
See [report handling](danger.md#4-the-report-s4).

## Questions

### B2: annotations without a column

Steward findings have a path and optional line when located. They carry
no column. The [CLI](../Sources/StewardCLI/Filter.swift) command `steward filter --format github` can include a
column from the log.

### B3: report formats other than SonarQube's API

The SonarQube parser reads `GET /api/issues/search` responses.
Convert SARIF or Generic Issue Import reports before using that parser.

### B4: a broken build whose errors aren't on changed lines

The built-in rule groups errors off changed lines into one failure per
build log, showing up to five examples. Unlocated errors count only
when there are no located errors in that log, to avoid compiler repeats.

### B5: one diagnostic from two logs

The rule suppresses exact matches from earlier reports, comparing path,
line, column, severity, message and rule. The rule logs the count it omits and keeps repeats within one report. See the [quickstart](quickstart.md) for log setup.
