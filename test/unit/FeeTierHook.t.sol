// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {Rescuable} from "../../src/base/Rescuable.sol";
import {HookTestBase} from "../utils/HookTestBase.sol";
import {HookSaltMiner} from "../../script/lib/HookSaltMiner.sol";
import {TestToken, TestNft} from "../utils/TestTokens.sol";

contract FeeTierHookTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // ---------------------------------------------------------------- constructor / permissions

    function test_constructor_state() public view {
        assertEq(address(hook.poolManager()), address(manager));
        assertEq(hook.owner(), owner);
        assertEq(hook.verifier(), address(verifier));
        assertEq(hook.minFee(), MIN_FEE);
        assertEq(hook.maxFee(), MAX_FEE);
        assertEq(hook.feeStep(), FEE_STEP);
        assertFalse(hook.openingPaused());
        assertFalse(hook.openMode());
        address[] memory pairs = hook.pairAssets();
        assertEq(pairs.length, 3);
        assertTrue(hook.isPairAsset(address(0)));
        assertTrue(hook.isPairAsset(address(kntq)));
        assertTrue(hook.isPairAsset(address(montra)));
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, uint160(Hooks.BEFORE_INITIALIZE_FLAG));
    }

    function test_permissions_onlyBeforeInitialize() public view {
        Hooks.Permissions memory p = hook.getHookPermissions();
        assertTrue(p.beforeInitialize);
        assertFalse(
            p.afterInitialize || p.beforeAddLiquidity || p.afterAddLiquidity || p.beforeRemoveLiquidity
                || p.afterRemoveLiquidity || p.beforeSwap || p.afterSwap || p.beforeDonate || p.afterDonate
                || p.beforeSwapReturnDelta || p.afterSwapReturnDelta || p.afterAddLiquidityReturnDelta
                || p.afterRemoveLiquidityReturnDelta
        );
    }

    function test_constructor_revertsOnWrongAddressFlags() public {
        vm.expectPartialRevert(Hooks.HookAddressNotValid.selector);
        // plain CREATE: address will (almost surely) not carry exactly the beforeInitialize bit
        new FeeTierHook(IPoolManager(address(manager)), owner, address(0), defaultPairs(), MIN_FEE, MAX_FEE, FEE_STEP);
    }

    function test_constructor_revertsOnZeroPoolManager() public {
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        new FeeTierHook(IPoolManager(address(0)), owner, address(0), defaultPairs(), MIN_FEE, MAX_FEE, FEE_STEP);
    }

    function test_constructor_revertsOnZeroOwner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new FeeTierHook(
            IPoolManager(address(manager)), address(0), address(0), defaultPairs(), MIN_FEE, MAX_FEE, FEE_STEP
        );
    }

    function test_constructor_revertsOnInvalidFeeConfig() public {
        // must be deployed at a correctly mined address, otherwise the permission check fires first
        bytes memory code = hookInitCode(address(0), defaultPairs(), 3000, 30000, 0);
        (, bytes32 salt) = HookSaltMiner.find(address(this), HOOK_FLAGS, keccak256(code), 0);
        vm.expectRevert(FeeTierHook.InvalidFeeConfig.selector);
        new FeeTierHook{salt: salt}(IPoolManager(address(manager)), owner, address(0), defaultPairs(), 3000, 30000, 0);
    }

    // ---------------------------------------------------------------- happy path through the real PoolManager

    function test_open_nativePair_registers() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        assertEq(key.tickSpacing, 60);
        vm.expectEmit(true, true, true, true, address(hook));
        emit FeeTierHook.PoolOpened(key.toId(), address(meme), address(0), 3000, 60, SQRT_1_1, address(this), tx.origin);
        manager.initialize(key, SQRT_1_1);

        PoolId id = key.toId();
        assertTrue(hook.isRegistered(id));
        assertEq(hook.poolCount(), 1);
        assertEq(PoolId.unwrap(hook.poolIdAt(0)), PoolId.unwrap(id));
        assertEq(hook.tokenPoolCount(address(meme)), 1);
        FeeTierHook.PoolRecord memory r = hook.poolRecord(id);
        assertEq(r.token, address(meme));
        assertEq(r.pair, address(0));
        assertEq(r.fee, 3000);
        assertEq(r.tickSpacing, 60);
        assertEq(r.initializer, address(this));
        assertEq(r.openedAt, block.timestamp);
        assertTrue(r.exists);
        PoolKey memory back = hook.poolKeyOf(id);
        assertEq(PoolId.unwrap(back.toId()), PoolId.unwrap(id));
        (uint160 p,,,) = IPoolManager(address(manager)).getSlot0(id);
        assertEq(p, SQRT_1_1);
    }

    function test_open_allPairsAndTiers() public {
        address[3] memory pairs = [address(0), address(kntq), address(montra)];
        uint24[3] memory fees = [uint24(3000), 10000, 30000];
        int24[3] memory spacings = [int24(60), 200, 600];
        for (uint256 i = 0; i < 3; ++i) {
            for (uint256 j = 0; j < 3; ++j) {
                PoolKey memory key = keyFor(address(meme), pairs[i], fees[j]);
                assertEq(key.tickSpacing, spacings[j]);
                manager.initialize(key, SQRT_1_1);
                assertEq(hook.poolRecord(key.toId()).pair, pairs[i]);
                assertEq(hook.poolRecord(key.toId()).token, address(meme));
            }
        }
        assertEq(hook.poolCount(), 9);
        assertEq(hook.tokenPoolCount(address(meme)), 9);
        assertEq(hook.getPoolIds(0, 100).length, 9);
        assertEq(hook.getPoolIds(5, 100).length, 4);
        assertEq(hook.getPoolIds(9, 100).length, 0);
        assertEq(hook.getPoolIds(50, 100).length, 0);
        assertEq(hook.getTokenPoolIds(address(meme), 2, 3).length, 3);
        assertEq(hook.getTokenPoolIds(address(meme2), 0, 3).length, 0);
    }

    function test_open_tokenSideResolution_whenTokenSortsFirst() public {
        TestToken low = TestToken(address(uint160(address(kntq)) - 1));
        TestToken high = TestToken(address(uint160(address(kntq)) + 1));
        deployCodeTo("TestTokens.sol:TestToken", address(low));
        deployCodeTo("TestTokens.sol:TestToken", address(high));
        listToken(address(low));
        listToken(address(high));
        PoolKey memory k1 = keyFor(address(low), address(kntq), 5000);
        PoolKey memory k2 = keyFor(address(high), address(kntq), 5000);
        manager.initialize(k1, SQRT_1_1);
        manager.initialize(k2, SQRT_1_1);
        assertEq(hook.poolRecord(k1.toId()).token, address(low));
        assertEq(hook.poolRecord(k2.toId()).token, address(high));
        assertEq(hook.poolRecord(k1.toId()).pair, address(kntq));
    }

    function test_open_pairAssetAsTokenWhenEligible() public {
        // MONTRA is both a pair asset and an eligible launch token: MONTRA/HYPE and MONTRA/KNTQ must open
        verifier.set(address(montra), true);
        PoolKey memory k1 = keyFor(address(montra), address(0), 10000);
        PoolKey memory k2 = keyFor(address(montra), address(kntq), 10000);
        manager.initialize(k1, SQRT_1_1);
        manager.initialize(k2, SQRT_1_1);
        assertEq(hook.poolRecord(k1.toId()).token, address(montra));
        assertEq(hook.poolRecord(k2.toId()).token, address(montra));
        assertEq(hook.poolRecord(k2.toId()).pair, address(kntq));
    }

    function test_open_tieBreak_prefersStrictlyEligibleToken() public {
        verifier.set(address(montra), true);
        vm.prank(owner);
        hook.setOpenMode(true);
        PoolKey memory key = keyFor(address(montra), address(kntq), 4000);
        manager.initialize(key, SQRT_1_1);
        assertEq(hook.poolRecord(key.toId()).token, address(montra));
        assertEq(hook.poolRecord(key.toId()).pair, address(kntq));
    }

    // ---------------------------------------------------------------- every reject path

    function test_reject_paused() public {
        vm.prank(owner);
        hook.setOpeningPaused(true);
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        expectHookRevert(FeeTierHook.OpeningPaused.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_dynamicFee() public {
        PoolKey memory key = rawKey(address(meme), address(0), 0x800000, 60);
        expectHookRevert(FeeTierHook.DynamicFeeNotAllowed.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_feeBelowMin() public {
        PoolKey memory key = rawKey(address(meme), address(0), 2000, 40);
        expectHookRevert(FeeTierHook.FeeOutOfRange.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_feeAboveMax() public {
        PoolKey memory key = rawKey(address(meme), address(0), 31000, 620);
        expectHookRevert(FeeTierHook.FeeOutOfRange.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_feeOffGrid() public {
        PoolKey memory key = rawKey(address(meme), address(0), 3500, 70);
        expectHookRevert(FeeTierHook.FeeNotOnGrid.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_tickSpacingMismatch() public {
        PoolKey memory key = rawKey(address(meme), address(0), 10000, 60);
        expectHookRevert(FeeTierHook.TickSpacingMismatch.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_noPairAsset() public {
        listToken(address(meme2));
        PoolKey memory key = rawKey(address(meme), address(meme2), 3000, 60);
        expectHookRevert(FeeTierHook.NoPairAsset.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_tokenNotEligible() public {
        PoolKey memory key = rawKey(address(meme2), address(0), 3000, 60);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_twoPairAssetsNeitherEligible() public {
        PoolKey memory key = rawKey(address(kntq), address(0), 3000, 60);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_blockedOverridesListing() public {
        address[] memory list = new address[](1);
        list[0] = address(meme);
        vm.prank(lister);
        hook.setBlocked(list, true);
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_blockedOverridesOpenModeAndVerifier() public {
        verifier.set(address(meme2), true);
        vm.prank(owner);
        hook.setOpenMode(true);
        address[] memory list = new address[](1);
        list[0] = address(meme2);
        vm.prank(owner);
        hook.setBlocked(list, true);
        assertFalse(hook.isEligible(address(meme2)));
        PoolKey memory key = keyFor(address(meme2), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_duplicate() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        manager.initialize(key, SQRT_1_1);
        expectHookRevert(FeeTierHook.PoolAlreadyRegistered.selector);
        manager.initialize(key, SQRT_1_1 * 2);
        assertEq(hook.poolCount(), 1);
    }

    function test_reject_unlistedAfterRemoval() public {
        address[] memory list = new address[](1);
        list[0] = address(meme);
        vm.prank(lister);
        hook.setListed(list, false);
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_removedPairAsset() public {
        vm.prank(owner);
        hook.setPairAsset(address(kntq), false);
        PoolKey memory key = keyFor(address(meme), address(kntq), 3000);
        expectHookRevert(FeeTierHook.NoPairAsset.selector);
        manager.initialize(key, SQRT_1_1);
    }

    function test_reject_directCallNotPoolManager() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        vm.expectRevert(FeeTierHook.OnlyPoolManager.selector);
        hook.beforeInitialize(address(this), key, SQRT_1_1);
    }

    function test_unusedCallbacksRevert() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        ModifyLiquidityParams memory mp;
        SwapParams memory sp;
        BalanceDelta d;
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.afterInitialize(address(0), key, 0, 0);
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.beforeAddLiquidity(address(0), key, mp, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.afterAddLiquidity(address(0), key, mp, d, d, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.beforeRemoveLiquidity(address(0), key, mp, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.afterRemoveLiquidity(address(0), key, mp, d, d, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.beforeSwap(address(0), key, sp, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.afterSwap(address(0), key, sp, d, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.beforeDonate(address(0), key, 0, 0, "");
        vm.expectRevert(FeeTierHook.HookNotImplemented.selector);
        hook.afterDonate(address(0), key, 0, 0, "");
    }

    function test_poolsWithoutHookUnaffected() public {
        vm.prank(owner);
        hook.setOpeningPaused(true);
        PoolKey memory key =
            PoolKey(Currency.wrap(address(0)), Currency.wrap(address(meme2)), 1234, 7, IHooks(address(0)));
        manager.initialize(key, SQRT_1_1);
        (uint160 p,,,) = IPoolManager(address(manager)).getSlot0(key.toId());
        assertEq(p, SQRT_1_1);
        assertEq(hook.poolCount(), 0);
    }

    // ---------------------------------------------------------------- checkKey (frontend preflight)

    function test_checkKey_reasons() public {
        _assertReason(keyFor(address(meme), address(0), 3000), true, bytes4(0));
        PoolKey memory wrongHook = keyFor(address(meme), address(0), 3000);
        wrongHook.hooks = IHooks(address(0xBEEF));
        _assertReason(wrongHook, false, FeeTierHook.WrongHook.selector);
        PoolKey memory unordered = keyFor(address(meme), address(0), 3000);
        (unordered.currency0, unordered.currency1) = (unordered.currency1, unordered.currency0);
        _assertReason(unordered, false, FeeTierHook.CurrenciesOutOfOrder.selector);
        _assertReason(rawKey(address(meme), address(0), 0x800000, 60), false, FeeTierHook.DynamicFeeNotAllowed.selector);
        _assertReason(rawKey(address(meme), address(0), 100, 2), false, FeeTierHook.FeeOutOfRange.selector);
        _assertReason(rawKey(address(meme), address(0), 3050, 61), false, FeeTierHook.FeeNotOnGrid.selector);
        _assertReason(rawKey(address(meme), address(0), 3000, 10), false, FeeTierHook.TickSpacingMismatch.selector);
        _assertReason(rawKey(address(meme), address(meme2), 3000, 60), false, FeeTierHook.NoPairAsset.selector);
        _assertReason(rawKey(address(meme2), address(0), 3000, 60), false, FeeTierHook.TokenNotEligible.selector);
        manager.initialize(keyFor(address(meme), address(0), 3000), SQRT_1_1);
        _assertReason(keyFor(address(meme), address(0), 3000), false, FeeTierHook.PoolAlreadyRegistered.selector);
        vm.prank(owner);
        hook.setOpeningPaused(true);
        _assertReason(keyFor(address(meme), address(0), 4000), false, FeeTierHook.OpeningPaused.selector);
    }

    function _assertReason(PoolKey memory key, bool expectOk, bytes4 expectReason) internal view {
        (bool ok, bytes4 reason, address token,) = hook.checkKey(key);
        assertEq(ok, expectOk, "ok flag");
        assertEq(reason, expectReason, "reason");
        if (ok) assertEq(token, address(meme));
    }

    function test_buildPoolKey_sortsAndRejectsSame() public {
        PoolKey memory a = hook.buildPoolKey(address(meme), address(kntq), 7000);
        PoolKey memory b = hook.buildPoolKey(address(kntq), address(meme), 7000);
        assertEq(PoolId.unwrap(a.toId()), PoolId.unwrap(b.toId()));
        assertTrue(Currency.unwrap(a.currency0) < Currency.unwrap(a.currency1));
        assertEq(a.tickSpacing, 140);
        assertEq(address(a.hooks), address(hook));
        vm.expectRevert(FeeTierHook.SameAddress.selector);
        hook.buildPoolKey(address(meme), address(meme), 7000);
    }

    function test_poolKeyOf_unregisteredReverts() public {
        vm.expectRevert(FeeTierHook.PoolNotRegistered.selector);
        hook.poolKeyOf(PoolId.wrap(bytes32(uint256(1))));
    }

    // ---------------------------------------------------------------- fee grid + tick spacing (fuzz)

    function testFuzz_feeGrid_matchesRule(uint24 fee) public view {
        bool expected = fee >= MIN_FEE && fee <= MAX_FEE && (fee - MIN_FEE) % FEE_STEP == 0;
        assertEq(hook.isFeeAllowed(fee), expected);
    }

    function testFuzz_initialize_onlyGridFeesWithDerivedSpacing(uint24 fee, int24 spacing) public {
        fee = uint24(bound(fee, 1, 0x7FFFFF));
        spacing = int24(bound(spacing, 1, 32767));
        PoolKey memory key = rawKey(address(meme), address(0), fee, spacing);
        bool ok = hook.isFeeAllowed(fee) && spacing == int24(fee / 50);
        if (!ok) {
            vm.expectRevert();
            manager.initialize(key, SQRT_1_1);
            assertEq(hook.poolCount(), 0);
        } else {
            manager.initialize(key, SQRT_1_1);
            assertEq(hook.poolCount(), 1);
        }
    }

    function testFuzz_tickSpacingRule(uint24 fee) public view {
        fee = uint24(bound(fee, MIN_FEE, MAX_FEE));
        assertEq(int256(hook.tickSpacingForFee(fee)), int256(uint256(fee / 50)));
    }

    function test_tickSpacing_matchesV3Tiers() public view {
        assertEq(hook.tickSpacingForFee(3000), 60);
        assertEq(hook.tickSpacingForFee(10000), 200);
        assertEq(hook.tickSpacingForFee(30000), 600);
        assertEq(hook.tickSpacingForFee(500), 10);
    }

    function test_validFees_count() public view {
        uint256 n;
        for (uint24 f = 0; f <= 40000; f += 50) {
            if (hook.isFeeAllowed(f)) n++;
        }
        assertEq(n, 28);
        assertFalse(hook.isFeeAllowed(0x800000));
    }

    function testFuzz_setFeeConfig(uint24 lo, uint24 hi, uint24 step) public {
        bool valid = lo >= 100 && hi <= 100_000 && lo <= hi && step != 0 && lo % 50 == 0 && step % 50 == 0
            && (hi - lo) % step == 0;
        vm.prank(owner);
        if (!valid) {
            vm.expectRevert(FeeTierHook.InvalidFeeConfig.selector);
            hook.setFeeConfig(lo, hi, step);
        } else {
            hook.setFeeConfig(lo, hi, step);
            assertEq(hook.feeConfig().minFee, lo);
            assertEq(hook.feeConfig().maxFee, hi);
            assertEq(hook.feeConfig().feeStep, step);
        }
    }

    function test_setFeeConfig_halfStepGrid() public {
        vm.prank(owner);
        hook.setFeeConfig(3000, 30000, 500);
        assertTrue(hook.isFeeAllowed(3500));
        PoolKey memory key = keyFor(address(meme), address(0), 3500);
        assertEq(key.tickSpacing, 70);
        manager.initialize(key, SQRT_1_1);
        assertTrue(hook.isRegistered(key.toId()));
    }

    // ---------------------------------------------------------------- eligibility

    function test_listing_batchAddRemove() public {
        address[] memory list = new address[](3);
        list[0] = address(meme2);
        list[1] = address(0x1111);
        list[2] = address(meme2);
        vm.prank(lister);
        hook.setListed(list, true);
        assertTrue(hook.isListed(address(meme2)));
        assertEq(hook.listedTokenCount(), 3);
        address[] memory page = hook.listedTokens(0, 10);
        assertEq(page.length, 3);
        assertEq(hook.listedTokens(2, 10).length, 1);
        assertEq(hook.listedTokens(3, 10).length, 0);
        vm.prank(lister);
        hook.setListed(list, false);
        assertFalse(hook.isListed(address(meme2)));
        assertEq(hook.listedTokenCount(), 1);
    }

    function test_listing_rejectsZero() public {
        address[] memory list = new address[](1);
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        hook.setListed(list, true);
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        hook.setBlocked(list, true);
    }

    function test_listing_onlyListerOrOwner() public {
        address[] memory list = new address[](1);
        list[0] = address(meme2);
        vm.prank(stranger);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.setListed(list, true);
        vm.prank(stranger);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.setBlocked(list, true);
        vm.prank(owner);
        hook.setLister(lister, false);
        vm.prank(lister);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.setListed(list, true);
    }

    function test_openMode_allowsAnyNonZeroToken() public {
        assertFalse(hook.isEligible(address(meme2)));
        vm.prank(owner);
        hook.setOpenMode(true);
        assertTrue(hook.isEligible(address(meme2)));
        assertFalse(hook.isEligible(address(0)));
        manager.initialize(keyFor(address(meme2), address(kntq), 3000), SQRT_1_1);
        assertEq(hook.poolCount(), 1);
    }

    function test_verifier_answerControlsEligibility() public {
        assertFalse(hook.isEligible(address(meme2)));
        verifier.set(address(meme2), true);
        assertTrue(hook.isEligible(address(meme2)));
        manager.initialize(keyFor(address(meme2), address(0), 3000), SQRT_1_1);
        vm.prank(owner);
        hook.setVerifier(address(0));
        assertFalse(hook.isEligible(address(meme2)));
    }

    function test_verifier_failuresAreNotEligible() public {
        verifier.set(address(meme2), true);
        verifier.setMode(1);
        assertFalse(hook.isEligible(address(meme2)));
        verifier.setMode(2);
        assertFalse(hook.isEligible(address(meme2)));
        verifier.setMode(3);
        assertFalse(hook.isEligible(address(meme2)));
        PoolKey memory key = keyFor(address(meme2), address(0), 3000);
        expectHookRevert(FeeTierHook.TokenNotEligible.selector);
        manager.initialize(key, SQRT_1_1);
        vm.prank(owner);
        hook.setVerifier(address(0xdead));
        assertFalse(hook.isEligible(address(meme2)));
    }

    // ---------------------------------------------------------------- pause

    function test_pause_ownerAndLister() public {
        vm.prank(lister);
        hook.pauseOpening();
        assertTrue(hook.openingPaused());
        vm.prank(lister);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister));
        hook.setOpeningPaused(false);
        vm.prank(stranger);
        vm.expectRevert(FeeTierHook.NotListerOrOwner.selector);
        hook.pauseOpening();
        vm.prank(owner);
        hook.setOpeningPaused(false);
        assertFalse(hook.openingPaused());
        manager.initialize(keyFor(address(meme), address(0), 3000), SQRT_1_1);
    }

    function test_pause_doesNotAffectExistingPools() public {
        PoolKey memory key = keyFor(address(meme), address(0), 3000);
        manager.initialize(key, SQRT_1_1);
        vm.prank(owner);
        hook.setOpeningPaused(true);
        assertTrue(hook.isRegistered(key.toId()));
        (uint160 p,,,) = IPoolManager(address(manager)).getSlot0(key.toId());
        assertEq(p, SQRT_1_1);
    }

    // ---------------------------------------------------------------- owner-only + Ownable2Step

    function test_ownerOnly_allAdminFunctions() public {
        bytes memory err = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger);
        vm.startPrank(stranger);
        vm.expectRevert(err);
        hook.setFeeConfig(3000, 30000, 500);
        vm.expectRevert(err);
        hook.setOpeningPaused(true);
        vm.expectRevert(err);
        hook.setOpenMode(true);
        vm.expectRevert(err);
        hook.setVerifier(address(1));
        vm.expectRevert(err);
        hook.setPairAsset(address(1), true);
        vm.expectRevert(err);
        hook.setLister(stranger, true);
        vm.expectRevert(err);
        hook.emergencyWithdrawEth(payable(stranger), 0);
        vm.expectRevert(err);
        hook.emergencyWithdrawERC20(address(meme), stranger, 0);
        vm.expectRevert(err);
        hook.emergencyWithdrawERC721(address(meme), 0, stranger);
        vm.expectRevert(err);
        hook.transferOwnership(stranger);
        vm.stopPrank();
    }

    function test_listerCannotDoOwnerThings() public {
        bytes memory err = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, lister);
        vm.startPrank(lister);
        vm.expectRevert(err);
        hook.setOpenMode(true);
        vm.expectRevert(err);
        hook.setPairAsset(address(1), true);
        vm.expectRevert(err);
        hook.setVerifier(address(1));
        vm.expectRevert(err);
        hook.emergencyWithdrawEth(payable(lister), 0);
        vm.stopPrank();
    }

    function test_setLister_rejectsZero() public {
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        hook.setLister(address(0), true);
    }

    function test_setPairAsset_addRemove() public {
        vm.startPrank(owner);
        hook.setPairAsset(address(meme2), true);
        assertTrue(hook.isPairAsset(address(meme2)));
        assertEq(hook.pairAssets().length, 4);
        hook.setPairAsset(address(meme2), true);
        assertEq(hook.pairAssets().length, 4);
        hook.setPairAsset(address(meme2), false);
        assertFalse(hook.isPairAsset(address(meme2)));
        hook.setPairAsset(address(0), false);
        assertFalse(hook.isPairAsset(address(0)));
        vm.stopPrank();
    }

    function test_ownable2Step() public {
        address next = makeAddr("next");
        vm.prank(owner);
        hook.transferOwnership(next);
        assertEq(hook.owner(), owner);
        assertEq(hook.pendingOwner(), next);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        hook.acceptOwnership();
        vm.prank(next);
        hook.acceptOwnership();
        assertEq(hook.owner(), next);
        assertEq(hook.pendingOwner(), address(0));
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, owner));
        hook.setOpenMode(true);
        vm.prank(next);
        hook.setOpenMode(true);
    }

    // ---------------------------------------------------------------- emergency withdraws

    function test_emergencyWithdrawEth() public {
        vm.deal(stranger, 3 ether);
        vm.prank(stranger);
        (bool ok,) = address(hook).call{value: 3 ether}("");
        assertTrue(ok);
        address payable to = payable(makeAddr("to"));
        vm.prank(owner);
        hook.emergencyWithdrawEth(to, 2 ether);
        assertEq(to.balance, 2 ether);
        assertEq(address(hook).balance, 1 ether);
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        hook.emergencyWithdrawEth(payable(address(0)), 1);
        address noReceive = address(new NoReceive());
        vm.prank(owner);
        vm.expectRevert(Rescuable.NativeTransferFailed.selector);
        hook.emergencyWithdrawEth(payable(noReceive), 1);
    }

    function test_emergencyWithdrawERC20() public {
        meme.mint(address(hook), 100e18);
        address to = makeAddr("to");
        vm.prank(owner);
        hook.emergencyWithdrawERC20(address(meme), to, 60e18);
        assertEq(meme.balanceOf(to), 60e18);
        assertEq(meme.balanceOf(address(hook)), 40e18);
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        hook.emergencyWithdrawERC20(address(meme), address(0), 1);
    }

    function test_emergencyWithdrawERC721() public {
        TestNft nft = new TestNft();
        nft.mint(address(hook), 7);
        address to = makeAddr("to");
        vm.prank(owner);
        hook.emergencyWithdrawERC721(address(nft), 7, to);
        assertEq(nft.ownerOf(7), to);
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        hook.emergencyWithdrawERC721(address(nft), 7, address(0));
    }
}

contract NoReceive {}
