// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PoolRepricer} from "../../src/PoolRepricer.sol";
import {Rescuable} from "../../src/base/Rescuable.sol";
import {HookTestBase} from "../utils/HookTestBase.sol";
import {TestToken} from "../utils/TestTokens.sol";

/// @dev Offline end-to-end: open through the hook, add liquidity, swap, fees accrue at the tier, full exit,
/// plus the PoolRepricer (squatted-pool recovery) paths.
contract PoolLifecycleTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    PoolModifyLiquidityTest internal lpRouter;
    PoolSwapTest internal swapRouter;
    PoolRepricer internal repricer;
    IPoolManager internal pm;

    address internal lp = makeAddr("lp");
    address internal trader = makeAddr("trader");
    address internal fixer = makeAddr("fixer");

    function setUp() public override {
        super.setUp();
        pm = IPoolManager(address(manager));
        lpRouter = new PoolModifyLiquidityTest(pm);
        swapRouter = new PoolSwapTest(pm);
        repricer = new PoolRepricer(pm, owner);
        address[3] memory users = [lp, trader, fixer];
        for (uint256 i = 0; i < 3; ++i) {
            vm.deal(users[i], 1_000_000 ether);
            meme.mint(users[i], 1e30);
            kntq.mint(users[i], 1e30);
            vm.startPrank(users[i]);
            meme.approve(address(lpRouter), type(uint256).max);
            kntq.approve(address(lpRouter), type(uint256).max);
            meme.approve(address(swapRouter), type(uint256).max);
            kntq.approve(address(swapRouter), type(uint256).max);
            meme.approve(address(repricer), type(uint256).max);
            kntq.approve(address(repricer), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _fullRange(int24 spacing) internal pure returns (int24 lo, int24 hi) {
        lo = TickMath.minUsableTick(spacing);
        hi = TickMath.maxUsableTick(spacing);
    }

    function _addFull(PoolKey memory key, int256 liq, uint256 value) internal {
        (int24 lo, int24 hi) = _fullRange(key.tickSpacing);
        vm.prank(lp);
        lpRouter.modifyLiquidity{value: value}(key, ModifyLiquidityParams(lo, hi, liq, bytes32(0)), "");
    }

    function _swapExactIn(PoolKey memory key, bool zeroForOne, uint256 amountIn) internal {
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amountIn : 0;
        vm.prank(trader);
        swapRouter.swap{value: value}(
            key,
            SwapParams(
                zeroForOne, -int256(amountIn), zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            ),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _lpFees(PoolKey memory key, uint128 liq) internal view returns (uint256 f0, uint256 f1) {
        (uint256 g0, uint256 g1) = pm.getFeeGrowthGlobals(key.toId());
        f0 = FullMath.mulDiv(g0, liq, FixedPoint128.Q128);
        f1 = FullMath.mulDiv(g1, liq, FixedPoint128.Q128);
    }

    function test_feesAccrueAtChosenTier_andFullExit() public {
        uint24[3] memory fees = [uint24(3000), 10000, 30000];
        for (uint256 i = 0; i < 3; ++i) {
            PoolKey memory key = keyFor(address(meme), address(kntq), fees[i]);
            manager.initialize(key, SQRT_1_1);
            uint128 liq = 1_000e18;
            _addFull(key, int256(uint256(liq)), 0);
            assertEq(pm.getLiquidity(key.toId()), liq);

            uint256 amountIn = 10e18;
            _swapExactIn(key, true, amountIn);
            _swapExactIn(key, false, amountIn);
            (uint256 f0, uint256 f1) = _lpFees(key, liq);
            uint256 expected = amountIn * fees[i] / 1e6;
            assertApproxEqAbs(f0, expected, 2, "fee0 at tier");
            assertApproxEqAbs(f1, expected, 2, "fee1 at tier");

            uint256 m0 = meme.balanceOf(lp);
            uint256 k0 = kntq.balanceOf(lp);
            _addFull(key, -int256(uint256(liq)), 0);
            assertEq(pm.getLiquidity(key.toId()), 0);
            assertGt(meme.balanceOf(lp), m0);
            assertGt(kntq.balanceOf(lp), k0);
        }
        assertEq(meme.balanceOf(address(hook)), 0);
        assertEq(kntq.balanceOf(address(hook)), 0);
        assertEq(address(hook).balance, 0);
    }

    function test_nativePair_feesAndExit() public {
        PoolKey memory key = keyFor(address(meme), address(0), 10000);
        manager.initialize(key, SQRT_1_1);
        uint128 liq = 100e18;
        _addFull(key, int256(uint256(liq)), 200 ether);
        _swapExactIn(key, true, 1 ether);
        _swapExactIn(key, false, 1 ether);
        (uint256 f0, uint256 f1) = _lpFees(key, liq);
        assertApproxEqAbs(f0, 0.01 ether, 2);
        assertApproxEqAbs(f1, 0.01 ether, 2);
        uint256 eth0 = lp.balance;
        _addFull(key, -int256(uint256(liq)), 0);
        assertGt(lp.balance, eth0);
        assertEq(address(hook).balance, 0);
    }

    // ---------------------------------------------------------------- repricer

    function test_repricer_fixesSquattedEmptyPoolForFree() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        // attacker squats the tier at an absurd price
        vm.prank(stranger);
        manager.initialize(key, TickMath.getSqrtPriceAtTick(400_000));
        uint256 m0 = meme.balanceOf(fixer);
        uint256 k0 = kntq.balanceOf(fixer);
        vm.prank(fixer);
        (uint256 amountIn, uint256 amountOut) = repricer.reprice(key, SQRT_1_1, 1, fixer, block.timestamp);
        assertEq(amountIn, 0);
        assertEq(amountOut, 0);
        (uint160 p,,,) = pm.getSlot0(key.toId());
        assertEq(p, SQRT_1_1);
        assertEq(meme.balanceOf(fixer), m0);
        assertEq(kntq.balanceOf(fixer), k0);
        // and back up again (other direction)
        vm.prank(fixer);
        repricer.reprice(key, SQRT_1_1 * 2, 1, fixer, block.timestamp);
        (p,,,) = pm.getSlot0(key.toId());
        assertEq(p, SQRT_1_1 * 2);
        _addFull(key, 1e18, 0);
    }

    function test_repricer_withLiquidityPaysInputAndTakesOutput() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        manager.initialize(key, SQRT_1_1);
        _addFull(key, 1_000e18, 0);
        uint160 target = TickMath.getSqrtPriceAtTick(-600);
        Currency c0 = key.currency0;
        Currency c1 = key.currency1;
        uint256 in0 = c0.balanceOf(fixer);
        uint256 out0 = c1.balanceOf(fixer);
        vm.prank(fixer);
        (uint256 amountIn, uint256 amountOut) = repricer.reprice(key, target, 1_000e18, fixer, block.timestamp);
        assertGt(amountIn, 0);
        assertGt(amountOut, 0);
        assertEq(in0 - c0.balanceOf(fixer), amountIn);
        assertEq(c1.balanceOf(fixer) - out0, amountOut);
        (uint160 p,,,) = pm.getSlot0(key.toId());
        assertEq(p, target);
        assertEq(meme.balanceOf(address(repricer)), 0);
        assertEq(kntq.balanceOf(address(repricer)), 0);
    }

    function test_repricer_nativeInputRefundsExcess() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        manager.initialize(key, SQRT_1_1);
        _addFull(key, 100e18, 200 ether);
        uint160 target = TickMath.getSqrtPriceAtTick(-300);
        uint256 bal = fixer.balance;
        vm.prank(fixer);
        (uint256 amountIn,) = repricer.reprice{value: 50 ether}(key, target, 50 ether, fixer, block.timestamp);
        assertGt(amountIn, 0);
        assertLt(amountIn, 50 ether);
        assertEq(bal - fixer.balance, amountIn);
        assertEq(address(repricer).balance, 0);
    }

    function test_repricer_insufficientNativeValueReverts() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        manager.initialize(key, SQRT_1_1);
        _addFull(key, 100e18, 200 ether);
        vm.prank(fixer);
        vm.expectRevert(PoolRepricer.InsufficientNativeValue.selector);
        repricer.reprice{value: 1}(key, TickMath.getSqrtPriceAtTick(-300), 50 ether, fixer, block.timestamp);
    }

    function test_repricer_targetNotReachedReverts() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        manager.initialize(key, SQRT_1_1);
        _addFull(key, 1_000e18, 0);
        vm.prank(fixer);
        vm.expectRevert(PoolRepricer.TargetNotReached.selector);
        repricer.reprice(key, TickMath.getSqrtPriceAtTick(-6000), 1e18, fixer, block.timestamp);
    }

    function test_repricer_guards() public {
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        vm.startPrank(fixer);
        vm.expectRevert(PoolRepricer.PoolNotInitialized.selector);
        repricer.reprice(key, SQRT_1_1, 1, fixer, block.timestamp);
        vm.stopPrank();
        manager.initialize(key, SQRT_1_1);
        vm.startPrank(fixer);
        vm.expectRevert(PoolRepricer.AlreadyAtTarget.selector);
        repricer.reprice(key, SQRT_1_1, 1, fixer, block.timestamp);
        vm.expectRevert(PoolRepricer.Expired.selector);
        repricer.reprice(key, SQRT_1_1 * 2, 1, fixer, block.timestamp - 1);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        repricer.reprice(key, SQRT_1_1 * 2, 1, address(0), block.timestamp);
        vm.expectRevert(PoolRepricer.ZeroAmount.selector);
        repricer.reprice(key, SQRT_1_1 * 2, 0, fixer, block.timestamp);
        vm.expectRevert(PoolRepricer.UnexpectedNativeValue.selector);
        repricer.reprice{value: 1}(key, SQRT_1_1 * 2, 1, fixer, block.timestamp);
        vm.expectRevert(PoolRepricer.OnlyPoolManager.selector);
        repricer.unlockCallback("");
        vm.stopPrank();
    }

    function test_repricer_emergencyAndOwnerOnly() public {
        vm.deal(address(repricer), 1 ether);
        meme.mint(address(repricer), 10);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        repricer.emergencyWithdrawEth(payable(address(this)), 1);
        vm.startPrank(owner);
        repricer.emergencyWithdrawEth(payable(owner), 1 ether);
        repricer.emergencyWithdrawERC20(address(meme), owner, 10);
        vm.stopPrank();
        assertEq(owner.balance, 1 ether);
        assertEq(meme.balanceOf(owner), 10);
    }

    function test_repricer_constructorZero() public {
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        new PoolRepricer(IPoolManager(address(0)), owner);
    }
}
