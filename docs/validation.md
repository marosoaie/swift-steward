# Validating Steward

## At a glance

Use the [quickstart](quickstart.md) for a local run and the comparisons
below to interpret CI output. The [original validation evidence](https://github.com/marosoaie/swift-steward/blob/9a9476d2852bb8df1901c343e9499c2f486bd22c/docs/validation.md)
includes the per-run results and reproduction details.

## steward-playground

Seven pull requests exercised 14 runs with Python diagnostics converted
to SonarQube responses. Every reported finding matched a changed line.

## Clean installs

Run `steward --version` and check the version against the intended release.

<a id="the-maintainers-private-app"></a>

A job that never gets a runner provides no validation evidence.

## How each run was checked

Compare the log, job summary and pull request against the changed lines
at the head that actually ran. Sign in to read the job summary. On a
reopened pull request, check the merge commit before assuming it changed.
Inspect annotations with `GET /repos/{owner}/{repo}/check-runs/{id}/annotations`.
GitHub can add its own annotations on `.github`.

## NetNewsWire

In 38 runs on 16 app changes, the comparison found 406 findings on the
expected lines. A passing changed-line check alone cannot establish
that the app built successfully. Keep the build step's own exit status.

## CocoaLumberjack: a cold read

A port of a Dangerfile produced its expected size warning on the first
run and omitted all seven SwiftLint diagnostics outside the change.
See the [migration guide](migrating-from-danger-swift.md) and
[test rules against fixtures](rule-tests.md) to check expected findings.

## A pull request from a fork

Read the log and job summary. Steward skips posting to fork pull requests.
See [report handling](danger.md#4-the-report-s4).

<a id="findings"></a>

## Questions

### B2: annotations without a column

Steward findings have a path and optional line when located. They carry
no column. The CLI's `steward filter --format github` can include a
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
line, column, severity, message and rule. Repeats within one report
are separate. See the [quickstart](quickstart.md) for log setup.
