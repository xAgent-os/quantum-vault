#!/usr/bin/env bash
# Deploy the Quantum Vault factory to X Layer mainnet (chain id 196, gas in OKB). Dry run unless --broadcast.
# X Layer only: refuses any RPC that is not chain 196. There is no default RPC: bring your own endpoint.
#
#   export XLAYER_RPC_URL=https://<your X Layer mainnet RPC>
#   export DEPLOYER_PRIVATE_KEY=0x<key>        # only for --broadcast; keep it out of files and shell history
#   script/deploy-xlayer.sh                    # dry run: prints the factory and implementation addresses
#   script/deploy-xlayer.sh --broadcast        # deploys, writes deployments/196.json
set -euo pipefail
cd "$(dirname "$0")/.."

: "${XLAYER_RPC_URL:?set XLAYER_RPC_URL to your own X Layer mainnet RPC (no default is provided)}"
ID=$(cast chain-id --rpc-url "$XLAYER_RPC_URL")
[ "$ID" = 196 ] || { echo "the RPC reports chain $ID, not X Layer mainnet (196): refusing" >&2; exit 1; }
unset QVAULT_LOCAL_REHEARSAL # the local-rehearsal bypass never applies to a real deployment

case "${1:-}" in
  "")
    forge script script/Deploy.s.sol --rpc-url "$XLAYER_RPC_URL"
    ;;
  --broadcast)
    : "${DEPLOYER_PRIVATE_KEY:?set DEPLOYER_PRIVATE_KEY in the environment for --broadcast}"
    forge script script/Deploy.s.sol --rpc-url "$XLAYER_RPC_URL" --broadcast --slow
    echo "next: script/verify-xlayer.sh (Sourcify, and OKLink with OKLINK_API_KEY set)"
    ;;
  *)
    echo "usage: $0 [--broadcast]" >&2
    exit 2
    ;;
esac
