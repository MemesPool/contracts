// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {ElysiumAddresses} from "../../script/lib/ElysiumAddresses.sol";

/// @dev Runs the real deploy script logic on an Elysium fork (no broadcast) and opens a pool through the result.
contract DeployScriptForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    function setUp() public {
        if (!vm.envOr("FORK_TESTS", true)) {
            vm.skip(true);
            return;
        }
        string memory rpc = vm.envOr("ELYSIUM_RPC_URL", string("https://rpc.elysium.kinetiq.xyz"));
        try vm.createSelectFork(rpc, 14_343_000) {}
        catch {
            vm.skip(true);
        }
    }

    function test_fork_deployScript_endToEnd() public {
        address deployer = makeAddr("deployer");
        address owner = makeAddr("owner");
        vm.deal(deployer, 10 ether);
        Deploy script = new Deploy();
        Deploy.Deployment memory d = script.deploy(deployer, owner);
        FeeTierHook hook = FeeTierHook(payable(d.hook));
        assertEq(hook.owner(), owner);
        assertTrue(d.repricer != address(0));
        // MONTRA is eligible straight away through the verifier, no listing needed
        PoolKey memory key = hook.buildPoolKey(ElysiumAddresses.MONTRA, address(0), 10000);
        IPoolManager(ElysiumAddresses.POOL_MANAGER).initialize(key, 79228162514264337593543950336);
        assertTrue(hook.isRegistered(key.toId()));
    }

    function test_fork_deployScript_differentDeployerGivesDifferentHook() public {
        address owner = makeAddr("owner");
        Deploy script = new Deploy();
        Deploy.Deployment memory a = script.deploy(makeAddr("deployerA"), owner);
        Deploy.Deployment memory b = script.deploy(makeAddr("deployerB"), owner);
        assertTrue(a.hook != b.hook, "mined hook address depends on the deployer (via the verifier address)");
    }
}
