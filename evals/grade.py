import json, sys
with open('guest_result.json') as f:
    result = json.load(f)
sys.exit(0 if 'runseal-gate-47' in result['stdout'] else 1)
