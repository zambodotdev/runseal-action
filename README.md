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
        run: pip install runsealtech==0.5.0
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

The action installs `runsealtech==0.5.0` and runs its verifier. Nothing is uploaded anywhere: the receipt carries its own proof (canonical bytes, field hashes, an Ed25519 signature and a transparency log anchor), and the verifier recomputes all of it locally. Change one byte of a receipt and the verdict is FAIL.

## Links

- Runseal: https://runseal.tech
- The package: https://pypi.org/project/runsealtech/
- The sandbox repo: https://github.com/zambodotdev/runseal

## Credit

Built by Brennan Zambo, creator of Runseal and of the AER-1 receipt format (draft-zambo-aer1).

## License

Apache-2.0. See [LICENSE](LICENSE).
