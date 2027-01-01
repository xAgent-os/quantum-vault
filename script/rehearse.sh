#!/usr/bin/env bash
# Local X Layer rehearsal: a plain local anvil started with --chain-id 196 (X Layer mainnet's id; no RPC, no fork,
# nothing leaves this machine). Deploys the factory with script/Deploy.s.sol from an unlocked test address, puts a
# WOKB stand-in at the real WOKB address, then script/rehearsal.mjs creates one vault and runs WOTS-signed moves end
# to end (first spend that deploys the vault, transfers, WOKB wrap + ERC-20 transfer, skip-forward, guardian, regrow,
# guardian recovery), all relayed by a separate account. Prints gas and the OKB cost at an assumed gas price.
#
#   script/rehearse.sh                          # assumes 0.02 gwei (20000000 wei)
#   GAS_PRICE_WEI=100000000 script/rehearse.sh  # another gas price assumption
set -euo pipefail
cd "$(dirname "$0")/.."

ID=196
WOKB=0xe538905cf8410324e03A5A23C1c177a474D59b2b
export GAS_PRICE_WEI=${GAS_PRICE_WEI:-20000000}
PORT=${PORT:-8547}
RPC=http://127.0.0.1:$PORT
mkdir -p deployments/rehearsal
LOG=$(mktemp)
TMP=$(mktemp -d)
export ACCOUNTS_FILE=$TMP/accounts.json
ANVIL=""
trap 'kill $ANVIL 2>/dev/null || true; rm -rf "$TMP"; grep -iE "panic|error|thread" "$LOG" | head -5 >&2; rm -f "$LOG"' EXIT

forge build --silent

# Base fee 0 so every transaction pays exactly GAS_PRICE_WEI.
anvil --chain-id "$ID" --port "$PORT" --base-fee 0 --silent >"$LOG" 2>&1 &
ANVIL=$!
for _ in $(seq 1 30); do
  if cast chain-id --rpc-url "$RPC" >/dev/null 2>&1; then break; fi
  sleep 0.5
done
[ "$(cast chain-id --rpc-url "$RPC")" = "$ID" ] || { echo "anvil did not come up as chain $ID" >&2; exit 1; }

# WOKB stand-in: MockWOKB's runtime code at the real X Layer WOKB address.
cast rpc anvil_setCode "$WOKB" "$(jq -r .deployedBytecode.object out/Mocks.sol/MockWOKB.json)" --rpc-url "$RPC" >/dev/null

# Fresh random addresses, impersonated and funded (no private key exists for them).
fresh() { python3 -c 'import secrets; print("0x" + secrets.token_hex(20))'; }
DEPLOYER=$(fresh); RELAYER=$(fresh); OLD_WALLET=$(fresh)
for a in "$DEPLOYER" "$RELAYER" "$OLD_WALLET"; do
  cast rpc anvil_impersonateAccount "$a" --rpc-url "$RPC" >/dev/null
  cast rpc anvil_setBalance "$a" 0x56bc75e2d63100000 --rpc-url "$RPC" >/dev/null # 100 OKB
done
printf '{"DEPLOYER":"%s","RELAYER":"%s","OLD_WALLET":"%s"}' "$DEPLOYER" "$RELAYER" "$OLD_WALLET" >"$ACCOUNTS_FILE"

# Broadcast log goes to a temp dir, so it never mixes with a real X Layer deployment's broadcast/ record.
env -u DEPLOYER_PRIVATE_KEY QVAULT_LOCAL_REHEARSAL=true FOUNDRY_BROADCAST="$TMP/broadcast" \
  DEPLOY_OUT=deployments/rehearsal/$ID-factory.json forge script script/Deploy.s.sol \
  --rpc-url "$RPC" --broadcast --unlocked --sender "$DEPLOYER" --with-gas-price "$GAS_PRICE_WEI" --slow 2>&1 |
  grep -E "factory|implementation|chain|ONCHAIN|Error" || true
DEPLOY_TX=$(jq -r '.receipts[0].transactionHash // empty' "$TMP"/broadcast/Deploy.s.sol/$ID/run-latest.json 2>/dev/null || true)
export DEPLOY_TX

node script/rehearsal.mjs "$RPC" deployments/rehearsal/$ID-factory.json deployments/rehearsal/$ID.json
