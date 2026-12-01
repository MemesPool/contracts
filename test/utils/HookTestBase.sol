// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {HookSaltMiner} from "../../script/lib/HookSaltMiner.sol";
import {TestToken, MockVerifier} from "./TestTokens.sol";

/// @dev Shared offline fixture: a fresh local PoolManager, three pair assets (native + two TESTTEST ERC20s standing in
/// for KNTQ / MONTRA), meme tokens, a mock verifier and the hook deployed at a mined CREATE2 address.
abstract contract HookTestBase is Test {
    uint24 internal constant MIN_FEE = 3000;
    uint24 internal constant MAX_FEE = 30000;
    uint24 internal constant FEE_STEP = 1000;
    uint160 internal constant HOOK_FLAGS = uint160(Hooks.BEFORE_INITIALIZE_FLAG);
    uint160 internal constant SQRT_1_1 = 79228162514264337593543950336;

    PoolManager internal manager;
    FeeTierHook internal hook;
    MockVerifier internal verifier;
    TestToken internal kntq;
    TestToken internal montra;
    TestToken internal meme;
    TestToken internal meme2;

    address internal owner = makeAddr("owner");
    address internal lister = makeAddr("lister");
    address internal stranger = makeAddr("stranger");

    function setUp() public virtual {
        manager = new PoolManager(address(this));
        verifier = new MockVerifier();
        kntq = new TestToken();
        montra = new TestToken();
        meme = new TestToken();
        meme2 = new TestToken();
        hook = deployHook(address(verifier), defaultPairs(), MIN_FEE, MAX_FEE, FEE_STEP);
        vm.startPrank(owner);
        hook.setLister(lister, true);
        address[] memory list = new address[](1);
        list[0] = address(meme);
        hook.setListed(list, true);
        vm.stopPrank();
    }

    function defaultPairs() internal view returns (address[] memory pairs) {
        pairs = new address[](3);
        pairs[0] = address(0);
        pairs[1] = address(kntq);
        pairs[2] = address(montra);
    }

    function hookInitCode(address verifier_, address[] memory pairs, uint24 lo, uint24 hi, uint24 step)
        internal
        view
        returns (bytes memory)
    {
        return abi.encodePacked(
            type(FeeTierHook).creationCode,
            abi.encode(IPoolManager(address(manager)), owner, verifier_, pairs, lo, hi, step)
        );
    }

    function deployHook(address verifier_, address[] memory pairs, uint24 lo, uint24 hi, uint24 step)
        internal
        returns (FeeTierHook h)
    {
        bytes memory code = hookInitCode(verifier_, pairs, lo, hi, step);
        (address predicted, bytes32 salt) = HookSaltMiner.find(address(this), HOOK_FLAGS, keccak256(code), 0);
        h = new FeeTierHook{salt: salt}(IPoolManager(address(manager)), owner, verifier_, pairs, lo, hi, step);
        assertEq(address(h), predicted, "mined address");
    }

    function keyFor(address a, address b, uint24 fee) internal view returns (PoolKey memory) {
        return hook.buildPoolKey(a, b, fee);
    }

    function rawKey(address a, address b, uint24 fee, int24 spacing) internal view returns (PoolKey memory) {
        (address c0, address c1) = a < b ? (a, b) : (b, a);
        return PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, spacing, IHooks(address(hook)));
    }

    function expectHookRevert(bytes4 err) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.beforeInitialize.selector,
                abi.encodeWithSelector(err),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
    }

    function listToken(address t) internal {
        address[] memory list = new address[](1);
        list[0] = t;
        vm.prank(owner);
        hook.setListed(list, true);
    }
}
