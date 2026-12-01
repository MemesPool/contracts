// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/console2.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPoolInitializer_v4} from "@uniswap/v4-periphery/src/interfaces/IPoolInitializer_v4.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {ElysiumAddresses} from "../../script/lib/ElysiumAddresses.sol";
import {ForkBase} from "./ForkBase.sol";

/// @dev Run: forge test --match-path test/fork/ForkElysium.t.sol -vv
/// (uses ELYSIUM_RPC_URL or the public RPC; pinned to FORK_BLOCK; skipped if unreachable)
contract ForkElysiumTest is ForkBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 internal constant SQRT_1_1 = 79228162514264337593543950336;

    function test_fork_infraHasCode() public view {
        assertGt(ElysiumAddresses.POOL_MANAGER.code.length, 0);
        assertGt(ElysiumAddresses.POSITION_MANAGER.code.length, 0);
        assertGt(ElysiumAddresses.UNIVERSAL_ROUTER.code.length, 0);
        assertGt(ElysiumAddresses.PERMIT2.code.length, 0);
        assertGt(ElysiumAddresses.STATE_VIEW.code.length, 0);
        assertGt(ElysiumAddresses.CREATE2_FACTORY.code.length, 0);
        assertGt(ElysiumAddresses.WHYPE.code.length, 0);
        assertEq(address(posm.poolManager()), ElysiumAddresses.POOL_MANAGER);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, uint160(Hooks.BEFORE_INITIALIZE_FLAG));
        assertEq(hook.owner(), owner);
    }

    /// The core proof: 3 tiers x 3 pair assets, each opened + seeded atomically through PositionManager.multicall,
    /// swapped both ways through the real Universal Router, LP fees measured, collected, then the full exit.
    function test_fork_fullLifecycle_allTiersAllPairs() public {
        uint24[3] memory fees = [uint24(3000), 10000, 30000];
        address[3] memory pairs = [HYPE, KNTQ, MONTRA];
        for (uint256 i = 0; i < 3; ++i) {
            for (uint256 j = 0; j < 3; ++j) {
                _lifecycle(address(tt), pairs[j], fees[i], (i + j) % 2 == 0);
            }
        }
        assertEq(hook.poolCount(), 9);
        assertEq(hook.tokenPoolCount(address(tt)), 9);
        _assertHookEmpty();
    }

    /// Real launchpad token through the trustless verifier path (MONTRA is graduated at the pinned block).
    function test_fork_realGraduatedToken_viaVerifier() public {
        assertTrue(verifier.isEligible(MONTRA));
        assertFalse(hook.isListed(MONTRA));
        _lifecycle(MONTRA, HYPE, 10000, true);
        _lifecycle(MONTRA, KNTQ, 5000, false);
        assertEq(hook.poolRecord(hook.buildPoolKey(MONTRA, KNTQ, 5000).toId()).token, MONTRA);
        _assertHookEmpty();
    }

    function test_fork_verifier_realTokens() public view {
        assertTrue(verifier.isEligible(0x547A2a9C5AF6E4372EAD794e80EaF3F42dbBaaaC)); // BLOB, stage 4
        assertTrue(verifier.isEligible(0x5eBd8EfB0ff0387702365Ec0BACcDA20621F54eb)); // YTR, stage 4
        assertFalse(verifier.isEligible(0x345D1e58EA14D2BFeEAADCB9d5C13AA74D30C590)); // stage 0 (not graduated)
        assertFalse(verifier.isEligible(0x90b8119b267d92292F0b89b35C0503B71b7a53Ef)); // stage 0
        assertFalse(verifier.isEligible(KNTQ)); // not a launch token
        assertFalse(verifier.isEligible(ElysiumAddresses.WHYPE));
        assertFalse(verifier.isEligible(address(0)));
        (bool found, address h, bytes32 id, uint256 stage) = verifier.inspect(MONTRA);
        assertTrue(found);
        assertEq(h, ElysiumAddresses.LAUNCH_HOOK);
        assertEq(id, 0x3e373dfe40db272433dca58527abac38dbd7acb0b6c92090c202a1eac7272a1d);
        assertEq(stage, 4);
    }

    function test_fork_notGraduatedTokenCannotOpen() public {
        address notGrad = 0x345D1e58EA14D2BFeEAADCB9d5C13AA74D30C590;
        PoolKey memory key = hook.buildPoolKey(notGrad, HYPE, 10000);
        vm.prank(attacker);
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.beforeInitialize.selector,
                abi.encodeWithSelector(FeeTierHook.TokenNotEligible.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        pm.initialize(key, SQRT_1_1);
    }

    /// A third party cannot initialize a non-compliant pool with our hook, directly or via PositionManager.
    function test_fork_thirdPartyCannotInitNonCompliant() public {
        PoolKey[6] memory bad;
        bad[0] = _raw(address(tt), HYPE, 2000, 40); // fee below range
        bad[1] = _raw(address(tt), HYPE, 3500, 70); // off grid
        bad[2] = _raw(address(tt), HYPE, 10000, 60); // wrong spacing
        bad[3] = _raw(address(tt), HYPE, 0x800000, 200); // dynamic fee
        bad[4] = _raw(address(tt), ElysiumAddresses.WHYPE, 3000, 60); // WHYPE is not a pair asset
        bad[5] = _raw(attacker, HYPE, 3000, 60); // not eligible
        for (uint256 i = 0; i < bad.length; ++i) {
            vm.prank(attacker);
            vm.expectRevert();
            pm.initialize(bad[i], SQRT_1_1);
            vm.prank(attacker);
            int24 t = posm.initializePool(bad[i], SQRT_1_1);
            assertEq(t, type(int24).max, "posm swallows the revert");
            assertEq(_price(bad[i]), 0, "pool must stay uninitialized");
        }
        assertEq(hook.poolCount(), 0);

        vm.prank(owner);
        hook.setOpeningPaused(true);
        PoolKey memory good = hook.buildPoolKey(address(tt), HYPE, 3000);
        vm.prank(attacker);
        vm.expectRevert();
        pm.initialize(good, SQRT_1_1);
        vm.prank(owner);
        hook.setOpeningPaused(false);
        vm.prank(attacker);
        pm.initialize(good, SQRT_1_1);
        assertEq(hook.poolRecord(good.toId()).initializer, attacker);
    }

    /// Pools that do not use our hook are completely unaffected (even with our hook paused).
    function test_fork_poolsWithoutHookUnaffected() public {
        vm.prank(owner);
        hook.setOpeningPaused(true);
        PoolKey memory key = PoolKey(Currency.wrap(HYPE), Currency.wrap(address(tt)), 3000, 60, IHooks(address(0)));
        (uint256 tokenId,) = _openAndSeed(key, SQRT_1_1, 100e18, 50);
        assertEq(IERC721(address(posm)).ownerOf(tokenId), lp);
        (uint256 out,) = _swap(key, true, 1 ether, trader);
        assertGt(out, 0);
        assertEq(hook.poolCount(), 0);
    }

    /// Squatting defence: an attacker initializes a compliant tier at a absurd price before the opener.
    /// The opener's atomic open+seed reverts on its max amounts (no loss), the repricer moves the empty pool to
    /// the intended price for free, and the opener seeds normally afterwards.
    function test_fork_squattedPool_recoveredWithRepricer() public {
        PoolKey memory key = hook.buildPoolKey(address(tt), KNTQ, 5000);
        vm.prank(attacker);
        pm.initialize(key, TickMath.getSqrtPriceAtTick(200_000));

        uint256 ttBefore = tt.balanceOf(lp);
        uint256 kBefore = IERC20(KNTQ).balanceOf(lp);
        vm.expectRevert();
        this.openAndSeedExternal(key, SQRT_1_1, 1_000e18, 100);
        assertEq(tt.balanceOf(lp), ttBefore);
        assertEq(IERC20(KNTQ).balanceOf(lp), kBefore);

        vm.prank(lp);
        (uint256 paid, uint256 got) = repricer.reprice(key, SQRT_1_1, 1, lp, block.timestamp);
        assertEq(paid, 0);
        assertEq(got, 0);
        assertEq(_price(key), SQRT_1_1);

        (uint256 tokenId,) = _openAndSeed(key, SQRT_1_1, 1_000e18, 100);
        assertEq(posm.getPositionLiquidity(tokenId), 1_000e18);
        assertEq(IERC721(address(posm)).ownerOf(tokenId), lp);
        assertEq(address(repricer).balance, 0);
        assertEq(tt.balanceOf(address(repricer)), 0);
    }

    function openAndSeedExternal(PoolKey memory key, uint160 p, uint128 liq, uint256 slip) external {
        _openAndSeed(key, p, liq, slip);
    }

    /// Admin can rescue stray HYPE / ERC20 sent to the hook, verifier and repricer; nobody else can.
    function test_fork_emergencyWithdraws() public {
        address payable[3] memory targets =
            [payable(address(hook)), payable(address(verifier)), payable(address(repricer))];
        for (uint256 i = 0; i < 3; ++i) {
            address t = targets[i];
            vm.prank(trader);
            (bool ok,) = t.call{value: 2 ether}("");
            assertTrue(ok);
            vm.prank(trader);
            IERC20(KNTQ).transfer(t, 5e18);
            vm.prank(trader);
            tt.transfer(t, 7e18);

            vm.prank(attacker);
            vm.expectRevert();
            FeeTierHook(payable(t)).emergencyWithdrawEth(payable(attacker), 1);

            address rescueTo = makeAddr("rescue");
            uint256 eth0 = rescueTo.balance;
            vm.startPrank(owner);
            FeeTierHook(payable(t)).emergencyWithdrawEth(payable(rescueTo), 2 ether);
            FeeTierHook(payable(t)).emergencyWithdrawERC20(KNTQ, rescueTo, 5e18);
            FeeTierHook(payable(t)).emergencyWithdrawERC20(address(tt), rescueTo, 7e18);
            vm.stopPrank();
            assertEq(rescueTo.balance - eth0, 2 ether);
            assertEq(t.balance, 0);
            assertEq(IERC20(KNTQ).balanceOf(t), 0);
            assertEq(tt.balanceOf(t), 0);
        }
    }

    /// Gas of PoolManager.initialize: plain pool vs our hook (listed token) vs our hook (verifier path).
    function test_fork_gas_initializeOverhead() public {
        PoolKey memory plain = PoolKey(Currency.wrap(HYPE), Currency.wrap(address(tt)), 3000, 60, IHooks(address(0)));
        PoolKey memory listed = hook.buildPoolKey(address(tt), HYPE, 3000);
        PoolKey memory verified = hook.buildPoolKey(MONTRA, HYPE, 3000);
        uint256 g = gasleft();
        pm.initialize(plain, SQRT_1_1);
        uint256 gPlain = g - gasleft();
        g = gasleft();
        pm.initialize(listed, SQRT_1_1);
        uint256 gListed = g - gasleft();
        g = gasleft();
        pm.initialize(verified, SQRT_1_1);
        uint256 gVerified = g - gasleft();
        console2.log("initialize, no hook", gPlain);
        console2.log("initialize, hook + listed token", gListed);
        console2.log("initialize, hook + verifier token", gVerified);
        assertLt(gListed - gPlain, 250_000);
        assertLt(gVerified - gPlain, 300_000);
    }

    // ---------------------------------------------------------------- internals

    function _raw(address a, address b, uint24 fee, int24 spacing) internal view returns (PoolKey memory) {
        (address c0, address c1) = a < b ? (a, b) : (b, a);
        return PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, spacing, IHooks(address(hook)));
    }

    function _assertHookEmpty() internal view {
        assertEq(address(hook).balance, 0);
        assertEq(tt.balanceOf(address(hook)), 0);
        assertEq(IERC20(KNTQ).balanceOf(address(hook)), 0);
        assertEq(IERC20(MONTRA).balanceOf(address(hook)), 0);
        assertEq(address(verifier).balance, 0);
    }

    function _lifecycle(address token, address pair, uint24 fee, bool burnOnly) internal {
        (PoolKey memory key, uint256 tokenId) = _openChecked(token, pair, fee);
        _swapAndCollect(key, tokenId, fee);
        _exitChecked(key, tokenId, burnOnly);
    }

    function _openChecked(address token, address pair, uint24 fee)
        internal
        returns (PoolKey memory key, uint256 tokenId)
    {
        key = hook.buildPoolKey(token, pair, fee);
        assertEq(key.tickSpacing, int24(uint24(fee / 50)));
        (bool ok,,,) = hook.checkKey(key);
        assertTrue(ok, "preflight");
        uint128 liq = 1_000e18;
        uint256 gasOpen;
        (tokenId, gasOpen) = _openAndSeed(key, SQRT_1_1, liq, 50);
        PoolId id = key.toId();
        assertTrue(hook.isRegistered(id));
        assertEq(hook.poolRecord(id).initializer, address(posm), "initializer is the PositionManager");
        assertEq(hook.poolRecord(id).token, token);
        assertEq(hook.poolRecord(id).pair, pair);
        assertEq(IERC721(address(posm)).ownerOf(tokenId), lp, "LP owns the NFT");
        assertEq(posm.getPositionLiquidity(tokenId), liq);
        assertEq(pm.getLiquidity(id), liq);
        assertEq(_protocolFee(key), 0, "no core protocol fee on this pool");
        console2.log("pool fee pips", fee);
        console2.log("  pair", pair);
        console2.log("  gas open+seed (multicall)", gasOpen);
    }

    function _swapAndCollect(PoolKey memory key, uint256 tokenId, uint24 fee) internal {
        uint128 amountIn = 10e18;
        (uint256 out0, uint256 gasSwap) = _swap(key, true, amountIn, trader);
        (uint256 out1,) = _swap(key, false, amountIn, trader);
        assertGt(out0, 0);
        assertGt(out1, 0);
        uint256 expectedFee = uint256(amountIn) * fee / 1e6;
        assertLt(out0, amountIn - expectedFee + 1, "fee charged on 0->1");
        (uint256 f0, uint256 f1) = _collect(key, tokenId, lp);
        assertApproxEqAbs(f0, expectedFee, 2, "LP fee in currency0 at tier");
        assertApproxEqAbs(f1, expectedFee, 2, "LP fee in currency1 at tier");
        (uint256 again0, uint256 again1) = _collect(key, tokenId, lp);
        assertEq(again0 + again1, 0, "fees cannot be collected twice");
        console2.log("  gas UR swap", gasSwap);
        console2.log("  LP fee collected (currency0)", f0);
    }

    function _exitChecked(PoolKey memory key, uint256 tokenId, bool burnOnly) internal {
        uint256 g = gasleft();
        (uint256 e0, uint256 e1) = burnOnly ? _exitBurn(key, tokenId, lp) : _exitDecreaseThenBurn(key, tokenId, lp);
        console2.log("  gas exit", g - gasleft());
        assertGt(e0, 0, "LP gets currency0 back");
        assertGt(e1, 0, "LP gets currency1 back");
        // the pool started 1:1 with 1000e18 liquidity: each side holds ~1000e18 +/- the net of the two swaps
        assertApproxEqRel(e0, 1_000e18, 0.02e18);
        assertApproxEqRel(e1, 1_000e18, 0.02e18);
        assertEq(pm.getLiquidity(key.toId()), 0, "pool fully drained of liquidity");
        try IERC721(address(posm)).ownerOf(tokenId) returns (address) {
            revert("position NFT should be burned");
        } catch {}
    }
}
