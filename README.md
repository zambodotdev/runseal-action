# Runseal Verify

[![Test: good receipt passes](https://github.com/zambodotdev/runseal-action/actions/workflows/test-pass.yml/badge.svg)](https://github.com/zambodotdev/runseal-action/actions/workflows/test-pass.yml)

Verify [Runseal](https://runseal.tech) AER-1 receipts in CI, so a tampered, incomplete or unverifiable eval run fails the build instead of shipping quietly.

Every Runseal run seals a verifiable receipt: a signed record that binds the code, the inputs, the environment and the outputs of the run. This action checks those receipts with the same independent verifier anyone can run offline (`runseal verify` from the [runsealtech](https://pypi.org/project/runsealtech/) package), and fails the job when a receipt does not check out.

## What it does

- Verifies one receipt, a directory of receipts, or a whole evidence pack.
- With a pre-registered run manifest, it proves completeness: the pack must cover exactly the runs that were committed to before anything ran, no gaps and no extras.
- Writes a verdict table to the job summary: every target, its receipt id and its PASS or FAIL verdict.
- Sets a `verdict` output (`PASS` or `FAIL`) for downstream steps.

## Usage

```yaml
name: Verify eval receipts

on:
  pull_request:

permissions:
  contents: read

jobs:
  evals:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with:
          python-version: "3.12"
      - name: Install Runseal
        run: pip install runsealtech==0.5.5
      - name: Run the eval suite (produces receipts)
        run: runseal run evals/score.py --out receipts/score-receipt.json
      - uses: actions/upload-artifact@v4
        with:
          name: eval-receipts
          path: receipts/

  verify:
    needs: evals
    runs-on: ubuntu-latest
    steps:
      - uses: actions/download-artifact@v4
        with:
          name: eval-receipts
          path: receipts
      - name: Verify the eval receipts
        uses: zambodotdev/runseal-action@v1
        with:
          receipt: receipts
```

A complete copy of this workflow lives in [examples/verify.yml](examples/verify.yml).

To verify receipts against a manifest you registered before the run:

```yaml
      - name: Verify the eval receipts against the manifest
        uses: zambodotdev/runseal-action@v1
        with:
          receipt: receipts
          manifest: run-manifest.json
```

## Inputs

| Input | Required | Default | Description |
| --- | --- | --- | --- |
| `receipt` | No | | Path to a receipt JSON file, or to a directory of receipt JSON files. Every receipt found is verified. |
| `pack` | No | | Path to a Runseal evidence pack JSON file, verified with `runseal verify-pack`. |
| `manifest` | No | | Path to a pre-registered run manifest JSON. With receipts, an evidence pack is built against the manifest so a missing or extra run fails. With a pack, the pack must embed this manifest. |
| `fail-on` | No | `any` | When to fail the job. `any` fails the job if any receipt or pack fails verification. `never` reports the verdict without failing. |

At least one of `receipt` or `pack` is required.

## Outputs

| Output | Description |
| --- | --- |
| `verdict` | The overall verdict: `PASS` or `FAIL`. |

## How verification works

The action installs `runsealtech==0.5.5` and runs its verifier. Nothing is uploaded anywhere: the receipt carries its own proof (canonical bytes, field hashes, an Ed25519 signature and a transparency log anchor), and the verifier recomputes all of it locally. Change one byte of a receipt and the verdict is FAIL.

## Links

- Runseal: https://runseal.tech
- The package: https://pypi.org/project/runsealtech/
- The sandbox repo: https://github.com/zambodotdev/runseal

## Credit

Built by Brennan Zambo, creator of Runseal and of the AER-1 receipt format (draft-zambo-aer1).

## License

Apache-2.0. See [LICENSE](LICENSE).

## Gate a merge on the evidence pack

Author: Brennan Zambo

### What the gate does

Every Runseal run seals its work into a verifiable receipt. An evidence pack collects those receipts into one file that anyone can recheck offline.

This Action verifies the pack in CI. It recomputes the pack hash and the merkle root, rechecks every receipt inside it, and prints a per receipt grade tally with `runseal verify-pack --tally`. If any check fails, the verdict is FAIL.

Put the verify job on a pull request and make it a required status check, and the rule is simple:

A run that does not seal does not merge.

A genuine pack passes and the pull request can merge. A tampered pack, a missing run, or a run whose output was edited after sealing fails the check and the merge stays blocked until the run is fixed and sealed again.

### Minimal workflow

One job runs the eval and uploads the evidence pack as an artifact. A second job downloads it and verifies it with the Action. Save this as a workflow file under `.github/workflows/` in your repository:

```yaml
name: Gate merge on the evidence pack

on:
  pull_request:

permissions:
  contents: read

jobs:
  evals:
    name: Run evals and build the evidence pack
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Allow unprivileged namespaces for the sealed run
        run: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
      - name: Install system Python
        run: sudo apt-get update && sudo apt-get install -y python3 python3-venv
      - name: Install Runseal
        run: python3 -m venv .venv && .venv/bin/python -m pip install "runsealtech>=0.5.16"
      - name: Run the eval suite (produces a receipt)
        run: mkdir -p receipts && .venv/bin/runseal run evals/score.py --grader evals/grade.py --out receipts/score-receipt.json
      - name: Build the evidence pack from the receipt
        run: .venv/bin/runseal evidence-pack receipts/score-receipt.json --out evidence-pack.json
      - name: Upload the evidence pack
        uses: actions/upload-artifact@v4
        with:
          name: evidence-pack
          path: evidence-pack.json

  verify:
    name: Verify the evidence pack
    needs: evals
    runs-on: ubuntu-latest
    steps:
      - name: Download the evidence pack
        uses: actions/download-artifact@v4
        with:
          name: evidence-pack
          path: .
      - name: Verify the evidence pack and gate the merge
        uses: zambodotdev/runseal-action@v2
        with:
          pack: evidence-pack.json
          fail-on: any
```

The full example also ships in this repository as `examples/gate.yml`. Change the eval command and the receipt path to match your own suite. Everything else stays the same.

### Make the verify job a required status check

A workflow on its own only reports. Branch protection is what turns the report into a gate. Do this once per repository:

1. Open the repository on GitHub and go to Settings.
2. Open Branches.
3. Under Branch protection rules, choose Add classic branch protection rule, or edit the rule that already covers your default branch.
4. Set Branch name pattern to your default branch name, for example `main`.
5. Turn on Require status checks to pass before merging.
6. In the status checks search box, search for the verify job and add its check. It appears under the name used in the workflow, for example Verify the evidence pack. The check only appears in the search after the workflow has run at least once on a pull request, so open one test pull request first if the list is empty.
7. Save the rule with Save changes.

From then on, GitHub blocks the merge button on any pull request where that check is red, and allows the merge when it is green.

### The fail-on input

`fail-on` controls what a FAIL verdict does to the job:

* `fail-on: any` is the default and the gate setting. If any receipt or the pack itself fails verification, the job fails, the check goes red, and a required check blocks the merge.
* `fail-on: never` only reports. The job writes the verdict and the tally to the step summary and finishes green even on a FAIL verdict. Use it while you are rolling the gate out, or on a workflow that should warn without blocking. Do not use it on the required check, because a required check that never fails blocks nothing.

The Action also accepts a `receipt` input for a single receipt file or a directory of receipts, and a `manifest` input for a pre-registered run manifest. With a manifest, the pack must cover the manifest exactly, so a missing run or an extra run fails as well.
