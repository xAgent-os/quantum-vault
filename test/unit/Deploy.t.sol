// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {QuantumVaultFactory} from "../../src/QuantumVaultFactory.sol";

/// @notice The deploy script is X Layer only (chain id 196) and lands the factory at its CREATE2 address.
contract DeployScriptTest is Test {
    function test_deploy_refusesOtherChains() public {
        uint256[5] memory others = [uint256(1), 56, 8453, 1952, 31337];
        for (uint256 i; i < others.length; i++) {
            vm.chainId(others[i]);
            Deploy d = new Deploy();
            vm.expectRevert(bytes("X Layer only: chain id must be 196"));
            d.run();
        }
    }

    function test_deploy_xlayer() public {
        vm.chainId(196);
        Deploy d = new Deploy();
        QuantumVaultFactory f = d.run();
        assertEq(address(f), d.expected(), "CREATE2 address");
        assertGt(f.implementation().code.length, 0, "implementation deployed");
        // Idempotent: a second run finds the factory and records it.
        assertEq(address(d.run()), address(f));
    }
}
