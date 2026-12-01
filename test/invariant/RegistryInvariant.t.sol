// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {HookTestBase} from "../utils/HookTestBase.sol";

/// @dev Random walk over opens (valid and invalid keys), listing changes, pause and fee-config changes.
contract RegistryHandler is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    FeeTierHook internal hook;
    IPoolManager internal pm;
    address internal owner;
    address[] internal tokens;
    address[] internal pairs;

    PoolKey[] public attempted;
    uint256 public opened;

    constructor(
        FeeTierHook hook_,
        IPoolManager pm_,
        address owner_,
        address[] memory tokens_,
        address[] memory pairs_
    ) {
        hook = hook_;
        pm = pm_;
        owner = owner_;
        tokens = tokens_;
        pairs = pairs_;
    }

    function attemptedCount() external view returns (uint256) {
        return attempted.length;
    }

    function attemptedKey(uint256 i) external view returns (PoolKey memory) {
        return attempted[i];
    }

    function open(uint256 tSeed, uint256 pSeed, uint24 fee, int24 spacing, uint8 spacingMode, uint160 price) external {
        address a = tokens[tSeed % tokens.length];
        address b = pSeed % 4 == 3 ? tokens[(pSeed / 4) % tokens.length] : pairs[pSeed % pairs.length];
        if (a == b) return;
        // bias toward the grid so a large share of attempts can actually succeed
        fee = fee % 8 == 0 ? uint24(bound(fee, 2000, 32000)) : uint24(2000 + (uint256(fee) % 30) * 1000);
        spacing = spacingMode % 8 != 0 ? int24(fee / 50) : int24(bound(spacing, 1, 1000));
        price = uint160(bound(price, 4295128740, 1461446703485210103287273052203988822378723970341));
        (address c0, address c1) = a < b ? (a, b) : (b, a);
        PoolKey memory key = PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, spacing, IHooks(address(hook)));
        attempted.push(key);
        try pm.initialize(key, price) {
            opened++;
        } catch {}
    }

    function setListed(uint256 tSeed, bool listed) external {
        address[] memory list = new address[](1);
        list[0] = tokens[tSeed % tokens.length];
        vm.prank(owner);
        hook.setListed(list, listed);
    }

    function setPaused(uint8 x) external {
        // pause rarely so most walks spend most of their time open
        vm.prank(owner);
        hook.setOpeningPaused(x % 16 == 7);
    }

    function setFeeStep(bool half) external {
        vm.prank(owner);
        hook.setFeeConfig(3000, 30000, half ? 500 : 1000);
    }
}

contract RegistryInvariantTest is HookTestBase {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    RegistryHandler internal handler;

    function setUp() public override {
        super.setUp();
        address[] memory toks = new address[](3);
        toks[0] = address(meme);
        toks[1] = address(meme2);
        toks[2] = address(montra);
        listToken(address(meme2));
        listToken(address(montra));
        handler = new RegistryHandler(hook, IPoolManager(address(manager)), owner, toks, defaultPairs());
        targetContract(address(handler));
        bytes4[] memory sels = new bytes4[](4);
        sels[0] = RegistryHandler.open.selector;
        sels[1] = RegistryHandler.setListed.selector;
        sels[2] = RegistryHandler.setPaused.selector;
        sels[3] = RegistryHandler.setFeeStep.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: sels}));
    }

    /// every successful PoolManager.initialize with our hook is registered exactly once, nothing else is
    function invariant_countMatchesSuccessfulOpens() public view {
        assertEq(hook.poolCount(), handler.opened());
    }

    /// every registered pool is initialized in the PoolManager, its stored record rebuilds the same PoolId,
    /// and it satisfies the fee/spacing/pair rules that were in force
    function invariant_recordsConsistent() public view {
        IPoolManager pm = IPoolManager(address(manager));
        uint256 n = hook.poolCount();
        uint256 byToken;
        for (uint256 i = 0; i < n; ++i) {
            PoolId id = hook.poolIdAt(i);
            assertTrue(hook.isRegistered(id));
            FeeTierHook.PoolRecord memory r = hook.poolRecord(id);
            PoolKey memory key = hook.poolKeyOf(id);
            assertEq(PoolId.unwrap(key.toId()), PoolId.unwrap(id));
            (uint160 p,,,) = pm.getSlot0(id);
            assertGt(p, 0);
            assertEq(int256(r.tickSpacing), int256(uint256(r.fee / 50)));
            assertTrue(r.fee >= 3000 && r.fee <= 30000 && r.fee % 500 == 0);
            assertTrue(hook.isPairAsset(r.pair));
            assertTrue(r.token != address(0) && r.token != r.pair);
        }
        address[4] memory all = [address(meme), address(meme2), address(montra), address(kntq)];
        for (uint256 j = 0; j < all.length; ++j) {
            byToken += hook.tokenPoolCount(all[j]);
        }
        assertEq(byToken, n);
    }

    /// an attempted key is initialized in the PoolManager iff it is registered (no bypass of the gate)
    function invariant_noUnregisteredInitializedPool() public view {
        IPoolManager pm = IPoolManager(address(manager));
        uint256 n = handler.attemptedCount();
        for (uint256 i = 0; i < n; ++i) {
            PoolKey memory key = handler.attemptedKey(i);
            (uint160 p,,,) = pm.getSlot0(key.toId());
            assertEq(p != 0, hook.isRegistered(key.toId()));
        }
    }

    /// sanity: the handler's open path really opens pools (guards against a vacuous invariant campaign)
    function test_handlerOpensPools() public {
        for (uint256 i = 0; i < 40; ++i) {
            handler.open(i, i * 4, uint24(i), 0, 1, 79228162514264337593543950336);
        }
        assertGt(handler.opened(), 10);
        assertEq(hook.poolCount(), handler.opened());
        invariant_recordsConsistent();
        invariant_noUnregisteredInitializedPool();
    }

    function invariant_hookHoldsNothing() public view {
        assertEq(address(hook).balance, 0);
        assertEq(meme.balanceOf(address(hook)), 0);
        assertEq(kntq.balanceOf(address(hook)), 0);
    }
}
