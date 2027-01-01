#!/usr/bin/env bash
# Verify the deployed factory and implementation on X Layer mainnet (chain id 196): Sourcify always, the OKLink
# X Layer explorer when OKLINK_API_KEY is set (an API key from your OKLink account). Reads deployments/196.json.
# Wait a minute or two after the deployment before running it.
#
#   export XLAYER_RPC_URL=https://<your X Layer mainnet RPC>   # used to check the chain and the deployed code
#   export OKLINK_API_KEY=<key>                              # optional: skip to verify on Sourcify only
#   script/verify-xlayer.sh [deployments/196.json]
set -euo pipefail
cd "$(dirname "$0")/.."

REC=${1:-deployments/196.json}
[ -f "$REC" ] || { echo "no $REC: deploy first (script/deploy-xlayer.sh --broadcast)" >&2; exit 1; }
[ "$(jq -r .chainId "$REC")" = 196 ] || { echo "$REC is not an X Layer (196) record" >&2; exit 1; }
FACTORY=$(jq -r .factory "$REC")
IMPL=$(jq -r .implementation "$REC")
: "${XLAYER_RPC_URL:?set XLAYER_RPC_URL to your own X Layer mainnet RPC}"
[ "$(cast chain-id --rpc-url "$XLAYER_RPC_URL")" = 196 ] || { echo "RPC is not X Layer mainnet (196)" >&2; exit 1; }
[ "$(cast code "$FACTORY" --rpc-url "$XLAYER_RPC_URL")" != 0x ] || { echo "no code at $FACTORY on X Layer" >&2; exit 1; }

IMPL_ARGS=$(cast abi-encode "constructor(address)" "$FACTORY")
OKLINK_URL=https://www.oklink.com/api/v5/explorer/contract/verify-source-code-plugin/XLAYER

echo "== Sourcify (chain 196)"
forge verify-contract "$FACTORY" src/QuantumVaultFactory.sol:QuantumVaultFactory --chain 196 --verifier sourcify --watch
forge verify-contract "$IMPL" src/QuantumVault.sol:QuantumVault --chain 196 --verifier sourcify --watch \
  --constructor-args "$IMPL_ARGS"

if [ -n "${OKLINK_API_KEY:-}" ]; then
  echo "== OKLink X Layer explorer"
  forge verify-contract "$FACTORY" src/QuantumVaultFactory.sol:QuantumVaultFactory --chain 196 \
    --verifier oklink --verifier-url "$OKLINK_URL" --verifier-api-key "$OKLINK_API_KEY" --watch
  forge verify-contract "$IMPL" src/QuantumVault.sol:QuantumVault --chain 196 \
    --verifier oklink --verifier-url "$OKLINK_URL" --verifier-api-key "$OKLINK_API_KEY" --watch \
    --constructor-args "$IMPL_ARGS"
else
  echo "OKLINK_API_KEY not set: skipped OKLink (Sourcify only)"
fi
