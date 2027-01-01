// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {QuantumVaultFactory} from "../src/QuantumVaultFactory.sol";

/// @notice Deploys QuantumVaultFactory (and, inside its constructor, the QuantumVault implementation) on X Layer
///         mainnet (chain id 196, gas in OKB) through the standard CREATE2 deployer. X Layer only: any other chain id
///         is refused. Idempotent: if the factory is already there it only records it.
///
///         RPC: your own X Layer endpoint in XLAYER_RPC_URL (there is no default). Use script/deploy-xlayer.sh,
///         which checks both variables and the chain id before it calls this script.
///         Signer: DEPLOYER_PRIVATE_KEY from the environment. Nothing in this repository holds a key. Without it the
///         script only simulates (dry run) from the --sender address; a broadcast without it is refused, except on
///         a local anvil rehearsal (--unlocked, chain id 196).
///
///         Dry run:  forge script script/Deploy.s.sol --rpc-url xlayer
///         Output (broadcast only): deployments/196.json, or the path in DEPLOY_OUT.
contract Deploy is Script {
    uint256 public constant XLAYER_CHAIN_ID = 196;
    /// @notice Wrapped OKB on X Layer mainnet. The vault does not depend on it; recorded for apps and tests.
    address public constant WOKB = 0xe538905cf8410324e03A5A23C1c177a474D59b2b;
    bytes32 public constant SALT = keccak256("xagent/qvault/factory/v1");

    function expected() public pure returns (address) {
        return vm.computeCreate2Address(SALT, keccak256(type(QuantumVaultFactory).creationCode), CREATE2_FACTORY);
    }

    function run() external returns (QuantumVaultFactory factory) {
        require(block.chainid == XLAYER_CHAIN_ID, "X Layer only: chain id must be 196");
        require(CREATE2_FACTORY.code.length != 0, "no CREATE2 deployer on this chain");
        bool broadcasting =
            vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume);
        uint256 pk = vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0));
        // A real broadcast must use the owner's key from the environment; only the local rehearsal (anvil, unlocked
        // sender, QVAULT_LOCAL_REHEARSAL=true) may broadcast without one.
        if (broadcasting && pk == 0) require(vm.envOr("QVAULT_LOCAL_REHEARSAL", false), "set DEPLOYER_PRIVATE_KEY");

        address want = expected();
        bool fresh = want.code.length == 0;
        if (fresh) {
            if (pk != 0) vm.startBroadcast(pk);
            else vm.startBroadcast();
            factory = new QuantumVaultFactory{salt: SALT}();
            vm.stopBroadcast();
            require(address(factory) == want, "factory address mismatch");
        } else {
            factory = QuantumVaultFactory(want);
        }
        address impl = factory.implementation();
        console2.log("chain", block.chainid, "(X Layer)");
        console2.log("factory", address(factory), fresh ? "(deployed now)" : "(already deployed)");
        console2.log("implementation", impl);
        if (pk != 0) console2.log("deployer", vm.addr(pk));

        // Only a real broadcast writes the record; a dry run just prints.
        if (!broadcasting) return factory;
        string memory k = "deploy";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeString(k, "network", "X Layer mainnet");
        vm.serializeAddress(k, "wokb", WOKB);
        vm.serializeAddress(k, "factory", address(factory));
        vm.serializeAddress(k, "implementation", impl);
        vm.serializeBytes32(k, "create2Salt", SALT);
        vm.serializeBytes32(k, "factoryCodeHash", address(factory).codehash);
        vm.serializeBytes32(k, "implementationCodeHash", impl.codehash);
        string memory json = vm.serializeUint(k, "block", block.number);
        string memory out = vm.envOr("DEPLOY_OUT", string.concat("deployments/", vm.toString(block.chainid), ".json"));
        vm.writeJson(json, out);
    }
}
