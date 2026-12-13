#!/usr/bin/env bash
# Runseal Verify: verify Runseal AER-1 receipts and evidence packs.
#
# Inputs arrive as environment variables from action.yml:
#   RS_RECEIPT   receipt file or directory of receipt files (optional)
#   RS_PACK      evidence pack file (optional)
#   RS_MANIFEST  pre-registered run manifest (optional)
#   RS_FAIL_ON   "any" (default) fails the job on any failure; "never" only reports
#
# Every verdict lands in $GITHUB_STEP_SUMMARY as a table with the receipt
# id and the verdict, and the overall verdict is written to $GITHUB_OUTPUT.
# A receipt that verifies PASS and is also stored in the public registry
# earns a proof section in the summary: the proof page link anyone can
# open, and the badge markdown for it, the same pass-gated rule the proof
# page itself uses. The registry lookup is best-effort only: it never
# changes a verdict and never fails the job.
set -u

SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
OUTPUT_FILE="${GITHUB_OUTPUT:-/dev/null}"
FAIL_ON="${RS_FAIL_ON:-any}"
REGISTRY="${RS_REGISTRY:-https://runseal-registry.netlify.app}"
CHECKS=0
FAILURES=0
PROOF_LINES=()

case "$FAIL_ON" in
  any|never) ;;
  *) echo "::warning::Unknown fail-on value '$FAIL_ON'; treating it as 'any'."; FAIL_ON="any" ;;
esac

{
  echo "## Runseal Verify"
  echo ""
  echo "| Target | Receipt ID | Verdict |"
  echo "| --- | --- | --- |"
} >> "$SUMMARY"

record() {
  # $1 target, $2 receipt id, $3 verdict (PASS or FAIL)
  echo "| $1 | $2 | $3 |" >> "$SUMMARY"
  CHECKS=$((CHECKS + 1))
  if [ "$3" != "PASS" ]; then
    FAILURES=$((FAILURES + 1))
  fi
}

receipt_id() {
  # Best-effort receipt id extraction: AER-1 envelopes carry a top level
  # "id"; older envelopes carry predicate.receipt_id inside the payload.
  python3 - "$1" <<'PY'
import base64
import json
import sys

path = sys.argv[1]
try:
    with open(path) as f:
        doc = json.load(f)
except Exception:
    print("(unreadable)")
    sys.exit(0)

rid = doc.get("id")
if not rid and isinstance(doc.get("receipt"), dict):
    rid = doc["receipt"].get("id")
if not rid and doc.get("payload"):
    try:
        payload = json.loads(base64.b64decode(doc["payload"]))
        rid = (payload.get("predicate") or {}).get("receipt_id")
    except Exception:
        pass
rid = rid or "(unknown id)"
if not isinstance(rid, str):
    rid = str(rid)
# Sanitize for the step summary table: strip all non-printable
# characters (including newline and carriage return) so a crafted
# id cannot inject a forged table row, and cap the length. A real
# receipt id is a UUID (36 chars); 64 leaves headroom and bounds
# any crafted value.
rid = "".join(ch for ch in rid if ch.isprintable())[:64]
print(rid or "(unknown id)")
PY
}

proof_for() {
  # $1 receipt id. If the id is stored in the public registry, print
  # the proof page URL for it; otherwise print nothing. The id is
  # restricted to the UUID alphabet before it goes anywhere near a
  # URL, and the lookup is capped at 30 seconds: a slow or absent
  # registry simply means no proof section, never a failed job.
  local id="$1"
  case "$id" in
    *[!A-Za-z0-9-]*) return 0 ;;
  esac
  if curl -fsS --max-time 30 -o /dev/null "$REGISTRY/receipts/$id" 2>/dev/null; then
    echo "https://runseal.tech/proof?r=$REGISTRY/receipts/$id"
  fi
}

verify_one() {
  # $1 receipt file
  local f="$1" id out rc proof
  id="$(receipt_id "$f")"
  out="$(runseal verify "$f" 2>&1)"
  rc=$?
  echo "$out"
  if [ $rc -eq 0 ] && printf '%s' "$out" | grep -q "VERDICT: PASS"; then
    record "$f" "$id" "PASS"
    proof="$(proof_for "$id")"
    if [ -n "$proof" ]; then
      PROOF_LINES+=("| \`$id\` | [Proof page]($proof) | \`[![Receipt verified](https://runseal.tech/assets/badge-receipt-verified.svg)]($proof)\` |")
    fi
  else
    record "$f" "$id" "FAIL"
  fi
}

verify_pack() {
  # $1 evidence pack file, $2 receipt id label
  local f="$1" out rc
  out="$(runseal verify-pack --tally "$f" 2>&1)"
  rc=$?
  echo "$out"
  if [ $rc -eq 0 ] && printf '%s' "$out" | grep -q "VERDICT: PASS"; then
    record "$f" "$2" "PASS"
  else
    record "$f" "$2" "FAIL"
  fi
}

manifest_binding_ok() {
  # $1 pack file, $2 manifest file. The pack must embed this manifest:
  # the manifest hash committed to before the run must match.
  python3 - "$1" "$2" <<'PY'
import json
import sys

pack_path, manifest_path = sys.argv[1], sys.argv[2]
try:
    with open(pack_path) as f:
        pack = json.load(f)
    with open(manifest_path) as f:
        given = json.load(f)
except Exception as e:
    print("FAIL: cannot read pack or manifest (%s)" % e)
    sys.exit(1)

embedded = pack.get("manifest")
if not embedded:
    print("FAIL: the pack embeds no manifest, so it is not bound to the given manifest")
    sys.exit(1)

want = given.get("manifest_sha256")
got = embedded.get("manifest_sha256") if isinstance(embedded, dict) else None
if want and got:
    if want == got:
        print("PASS: pack manifest hash matches the pre-registered manifest")
        sys.exit(0)
    print("FAIL: pack manifest hash %s does not match the given manifest %s" % (got, want))
    sys.exit(1)

if json.dumps(embedded, sort_keys=True) == json.dumps(given, sort_keys=True):
    print("PASS: pack embeds the given manifest")
    sys.exit(0)
print("FAIL: the pack embeds a different manifest than the one given")
sys.exit(1)
PY
}

finish() {
  local verdict="PASS"
  if [ $FAILURES -gt 0 ]; then
    verdict="FAIL"
  fi
  {
    echo ""
    echo "**Overall verdict: $verdict** ($CHECKS check(s), $FAILURES failure(s))"
    if [ ${#PROOF_LINES[@]} -gt 0 ]; then
      echo ""
      echo "### Proof pages"
      echo ""
      echo "These receipts verified here and are stored in the public registry, so anyone can open the proof page and check them again. Storing, verifying and looking up receipts in the registry is free for everyone."
      echo ""
      echo "| Receipt ID | Proof | Badge markdown |"
      echo "| --- | --- | --- |"
      for line in "${PROOF_LINES[@]}"; do
        echo "$line"
      done
    fi
  } >> "$SUMMARY"
  echo "verdict=$verdict" >> "$OUTPUT_FILE"
  if [ "$verdict" = "FAIL" ] && [ "$FAIL_ON" = "any" ]; then
    exit 1
  fi
  exit 0
}

if [ -z "${RS_RECEIPT:-}" ] && [ -z "${RS_PACK:-}" ]; then
  echo "::error::Runseal Verify needs at least one of the 'receipt' or 'pack' inputs."
  record "(no input)" "-" "FAIL"
  finish
fi

# Collect receipt files from the receipt input (file or directory).
RECEIPT_FILES=()
if [ -n "${RS_RECEIPT:-}" ]; then
  if [ -d "$RS_RECEIPT" ]; then
    while IFS= read -r f; do
      RECEIPT_FILES+=("$f")
    done < <(find "$RS_RECEIPT" -type f -name '*.json' | sort)
  elif [ -f "$RS_RECEIPT" ]; then
    RECEIPT_FILES+=("$RS_RECEIPT")
  else
    echo "::error::The receipt input '$RS_RECEIPT' is not a file or a directory."
    record "$RS_RECEIPT" "-" "FAIL"
    finish
  fi
  if [ ${#RECEIPT_FILES[@]} -eq 0 ]; then
    echo "::error::No receipt JSON files found under '$RS_RECEIPT'."
    record "$RS_RECEIPT" "-" "FAIL"
    finish
  fi
fi

# Receipts with a manifest and no pack: build the evidence pack against
# the manifest. Packing refuses on a missing or extra run, and
# verify-pack then re-checks every receipt and the coverage.
if [ -n "${RS_MANIFEST:-}" ] && [ -z "${RS_PACK:-}" ] && [ ${#RECEIPT_FILES[@]} -gt 0 ]; then
  BUILT_PACK="${RUNNER_TEMP:-/tmp}/runseal-evidence-pack.json"
  echo "Building an evidence pack from ${#RECEIPT_FILES[@]} receipt(s) against $RS_MANIFEST"
  if runseal evidence-pack "${RECEIPT_FILES[@]}" --manifest "$RS_MANIFEST" --out "$BUILT_PACK"; then
    verify_pack "$BUILT_PACK" "evidence pack (manifest bound)"
  else
    echo "::error::runseal evidence-pack refused: the receipts do not cover the manifest exactly."
    record "evidence-pack build" "manifest coverage" "FAIL"
  fi
elif [ ${#RECEIPT_FILES[@]} -gt 0 ]; then
  for f in "${RECEIPT_FILES[@]}"; do
    verify_one "$f"
  done
fi

# A supplied pack is verified as given. With a manifest, the pack must
# also embed that manifest.
if [ -n "${RS_PACK:-}" ]; then
  verify_pack "$RS_PACK" "evidence pack"
  if [ -n "${RS_MANIFEST:-}" ]; then
    if out="$(manifest_binding_ok "$RS_PACK" "$RS_MANIFEST")"; then
      echo "$out"
      record "$RS_PACK" "manifest binding" "PASS"
    else
      echo "$out"
      record "$RS_PACK" "manifest binding" "FAIL"
    fi
  fi
fi

finish
