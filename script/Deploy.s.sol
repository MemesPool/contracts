// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {FeeTierHook} from "../src/FeeTierHook.sol";
import {LaunchStageVerifier} from "../src/LaunchStageVerifier.sol";
import {PoolRepricer} from "../src/PoolRepricer.sol";
import {HookSaltMiner} from "./lib/HookSaltMiner.sol";
import {ElysiumAddresses} from "./lib/ElysiumAddresses.sol";

/// @notice Deploys LaunchStageVerifier (CREATE), FeeTierHook (CREATE2 through the 0x4e59 factory with a salt mined
/// at run time) and optionally PoolRepricer (CREATE). Pair assets (HYPE, KNTQ, MONTRA) and the fee grid are
/// constructor arguments, so the hook is fully configured in the deploy transaction itself.
///
/// The hook address depends on: the factory, the salt, and the init code, which embeds OWNER and the verifier
/// address; the verifier address depends on DEPLOYER and its nonce. A simulated address is therefore NOT final:
/// the real run re-mines against the live nonce and prints the result before anything is sent.
///
/// Env:
///   DEPLOYER        (required) address that will sign; must match --sender / the keystore on a real run
///   OWNER           (required) Ownable2Step owner of all three contracts (a Safe is recommended)
///   LISTER          (optional) granted the lister role, only applied when DEPLOYER == OWNER
///   FEE_MIN / FEE_MAX / FEE_STEP (optional, pips) default 3000 / 30000 / 1000
///   DEPLOY_REPRICER (optional) default true
///   SALT_START      (optional) first salt to try, default 0
///
/// Dry run (no broadcast, simulates against the live chain state):
///   DEPLOYER=0x... OWNER=0x... forge script script/Deploy.s.sol:Deploy --rpc-url $ELYSIUM_RPC_URL --sender $DEPLOYER
/// Real run: ONLY on an explicit order from the project owner, with a keystore account, e.g.
///   forge script script/Deploy.s.sol:Deploy --rpc-url $ELYSIUM_RPC_URL --account <name> --sender $DEPLOYER --broadcast --slow
contract Deploy is Script {
    struct Deployment {
        address verifier;
        address hook;
        bytes32 hookSalt;
        address repricer;
    }

    function run() external returns (Deployment memory d) {
        address deployer = vm.envAddress("DEPLOYER");
        address owner = vm.envAddress("OWNER");
        return deploy(deployer, owner);
    }

    struct Config {
        uint24 feeMin;
        uint24 feeMax;
        uint24 feeStep;
        bool withRepricer;
        address lister;
        uint256 saltStart;
    }

    function deploy(address deployer, address owner) public returns (Deployment memory d) {
        _preflight(deployer, owner);
        Config memory c = _config();

        uint64 nonce = vm.getNonce(deployer);
        address predictedVerifier = vm.computeCreateAddress(deployer, nonce);
        bytes memory hookInit = _hookInitCode(owner, predictedVerifier, c);
        (address predictedHook, bytes32 salt) = HookSaltMiner.find(
            ElysiumAddresses.CREATE2_FACTORY, uint160(Hooks.BEFORE_INITIALIZE_FLAG), keccak256(hookInit), c.saltStart
        );
        console2.log("deployer nonce", nonce);
        console2.log("predicted verifier", predictedVerifier);
        console2.log("predicted hook", predictedHook);
        console2.logBytes32(salt);

        vm.startBroadcast(deployer);
        LaunchStageVerifier verifier = new LaunchStageVerifier(owner, _launchHooks());
        require(address(verifier) == predictedVerifier, "verifier address drift");
        (bool ok, bytes memory ret) = ElysiumAddresses.CREATE2_FACTORY.call(abi.encodePacked(salt, hookInit));
        require(ok && ret.length == 20 && address(bytes20(ret)) == predictedHook, "hook CREATE2 failed");
        address repricer;
        if (c.withRepricer) repricer = address(new PoolRepricer(IPoolManager(ElysiumAddresses.POOL_MANAGER), owner));
        if (deployer == owner && c.lister != address(0)) FeeTierHook(payable(predictedHook)).setLister(c.lister, true);
        vm.stopBroadcast();

        d = Deployment({verifier: address(verifier), hook: predictedHook, hookSalt: salt, repricer: repricer});
        _postflight(d, owner, c);
        console2.log("verifier", d.verifier);
        console2.log("hook", d.hook);
        console2.log("repricer", d.repricer);
        if (deployer != owner) {
            console2.log("OWNER follow-ups: setLister(lister,true), setListed([...],true) if needed.");
        }
        console2.log("NOTE: addresses above are only final for this exact deployer nonce and init code.");
    }

    function _preflight(address deployer, address owner) internal view {
        require(block.chainid == ElysiumAddresses.CHAIN_ID, "not Elysium");
        require(owner != address(0) && deployer != address(0), "zero address");
        require(ElysiumAddresses.POOL_MANAGER.code.length > 0, "PoolManager missing");
        require(ElysiumAddresses.CREATE2_FACTORY.code.length > 0, "CREATE2 factory missing");
        require(ElysiumAddresses.LAUNCH_HOOK.code.length > 0, "launch hook missing");
    }

    function _config() internal view returns (Config memory c) {
        c.feeMin = uint24(vm.envOr("FEE_MIN", uint256(3000)));
        c.feeMax = uint24(vm.envOr("FEE_MAX", uint256(30000)));
        c.feeStep = uint24(vm.envOr("FEE_STEP", uint256(1000)));
        c.withRepricer = vm.envOr("DEPLOY_REPRICER", true);
        c.lister = vm.envOr("LISTER", address(0));
        c.saltStart = vm.envOr("SALT_START", uint256(0));
    }

    function _launchHooks() internal pure returns (address[] memory hooks) {
        hooks = new address[](1);
        hooks[0] = ElysiumAddresses.LAUNCH_HOOK;
    }

    function _pairs() internal pure returns (address[] memory pairs) {
        pairs = new address[](3);
        pairs[0] = address(0);
        pairs[1] = ElysiumAddresses.KNTQ;
        pairs[2] = ElysiumAddresses.MONTRA;
    }

    function _hookInitCode(address owner, address verifier, Config memory c) internal pure returns (bytes memory) {
        return abi.encodePacked(
            type(FeeTierHook).creationCode,
            abi.encode(
                IPoolManager(ElysiumAddresses.POOL_MANAGER), owner, verifier, _pairs(), c.feeMin, c.feeMax, c.feeStep
            )
        );
    }

    function _postflight(Deployment memory d, address owner, Config memory c) internal view {
        FeeTierHook hook = FeeTierHook(payable(d.hook));
        LaunchStageVerifier verifier = LaunchStageVerifier(payable(d.verifier));
        require(uint160(d.hook) & Hooks.ALL_HOOK_MASK == uint160(Hooks.BEFORE_INITIALIZE_FLAG), "flags");
        require(hook.owner() == owner && verifier.owner() == owner, "owner");
        require(address(hook.poolManager()) == ElysiumAddresses.POOL_MANAGER, "pm");
        require(hook.verifier() == d.verifier, "verifier");
        require(hook.isPairAsset(address(0)) && hook.isPairAsset(ElysiumAddresses.KNTQ), "pairs");
        require(hook.isPairAsset(ElysiumAddresses.MONTRA), "pairs");
        require(hook.minFee() == c.feeMin && hook.maxFee() == c.feeMax && hook.feeStep() == c.feeStep, "fees");
        require(verifier.isEligible(ElysiumAddresses.MONTRA), "verifier cannot see MONTRA graduated");
        if (d.repricer != address(0)) require(PoolRepricer(payable(d.repricer)).owner() == owner, "repricer owner");
    }
}
