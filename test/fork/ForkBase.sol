// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {IPoolInitializer_v4} from "@uniswap/v4-periphery/src/interfaces/IPoolInitializer_v4.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {PoolRepricer} from "../../src/PoolRepricer.sol";
import {HookSaltMiner} from "../../script/lib/HookSaltMiner.sol";
import {ElysiumAddresses} from "../../script/lib/ElysiumAddresses.sol";
import {TestToken} from "../utils/TestTokens.sol";

interface IUniversalRouter {
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
}

/// @dev Elysium (chain 99901) fork fixture against the REAL Uniswap v4 deployment. The whole suite is skipped
/// when the RPC is unreachable or FORK_TESTS=false.
abstract contract ForkBase is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint256 internal constant FORK_BLOCK = 14_343_000;
    uint8 internal constant UR_V4_SWAP = 0x10;

    IPoolManager internal pm = IPoolManager(ElysiumAddresses.POOL_MANAGER);
    IPositionManager internal posm = IPositionManager(ElysiumAddresses.POSITION_MANAGER);
    IUniversalRouter internal router = IUniversalRouter(ElysiumAddresses.UNIVERSAL_ROUTER);
    IAllowanceTransfer internal permit2 = IAllowanceTransfer(ElysiumAddresses.PERMIT2);

    address internal constant KNTQ = ElysiumAddresses.KNTQ;
    address internal constant MONTRA = ElysiumAddresses.MONTRA;
    address internal constant HYPE = address(0);

    bool internal forked;
    FeeTierHook internal hook;
    LaunchStageVerifier internal verifier;
    PoolRepricer internal repricer;
    TestToken internal tt;

    address internal owner = makeAddr("fork-owner");
    address internal lp = makeAddr("fork-lp");
    address internal trader = makeAddr("fork-trader");
    address internal attacker = makeAddr("fork-attacker");

    function setUp() public virtual {
        if (!vm.envOr("FORK_TESTS", true)) {
            vm.skip(true);
            return;
        }
        string memory rpc = vm.envOr("ELYSIUM_RPC_URL", string("https://rpc.elysium.kinetiq.xyz"));
        try vm.createSelectFork(rpc, FORK_BLOCK) {
            forked = true;
        } catch {
            vm.skip(true);
            return;
        }
        require(block.chainid == ElysiumAddresses.CHAIN_ID, "wrong chain");

        address[] memory launchHooks = new address[](1);
        launchHooks[0] = ElysiumAddresses.LAUNCH_HOOK;
        verifier = new LaunchStageVerifier(owner, launchHooks);
        hook = _deployHookViaFactory(address(verifier));
        repricer = new PoolRepricer(pm, owner);
        tt = new TestToken();
        address[] memory list = new address[](1);
        list[0] = address(tt);
        vm.prank(owner);
        hook.setListed(list, true);

        address[3] memory users = [lp, trader, attacker];
        for (uint256 i = 0; i < users.length; ++i) {
            vm.deal(users[i], 1_000_000 ether);
            tt.mint(users[i], 1e30);
            _fund(KNTQ, users[i], 10_000_000e18);
            _fund(MONTRA, users[i], 10_000_000e18);
            _approveAll(users[i], address(tt));
            _approveAll(users[i], KNTQ);
            _approveAll(users[i], MONTRA);
        }
    }

    function _deployHookViaFactory(address verifier_) internal returns (FeeTierHook h) {
        address[] memory pairs = new address[](3);
        pairs[0] = HYPE;
        pairs[1] = KNTQ;
        pairs[2] = MONTRA;
        bytes memory initCode = abi.encodePacked(
            type(FeeTierHook).creationCode,
            abi.encode(pm, owner, verifier_, pairs, uint24(3000), uint24(30000), uint24(1000))
        );
        (address predicted, bytes32 salt) = HookSaltMiner.find(
            ElysiumAddresses.CREATE2_FACTORY, uint160(Hooks.BEFORE_INITIALIZE_FLAG), keccak256(initCode), 0
        );
        (bool ok, bytes memory ret) = ElysiumAddresses.CREATE2_FACTORY.call(abi.encodePacked(salt, initCode));
        require(ok && ret.length == 20, "create2 failed");
        h = FeeTierHook(payable(address(bytes20(ret))));
        assertEq(address(h), predicted);
    }

    /// deal() first; if the token's storage layout defeats stdstore, take it from the largest known holder
    function _fund(address token, address to, uint256 amount) internal {
        try this.dealExternal(token, to, amount) {} catch {}
        if (IERC20(token).balanceOf(to) >= amount) return;
        vm.prank(ElysiumAddresses.POOL_MANAGER);
        IERC20(token).transfer(to, amount);
    }

    function dealExternal(address token, address to, uint256 amount) external {
        deal(token, to, amount);
    }

    function _approveAll(address user, address token) internal {
        vm.startPrank(user);
        IERC20(token).approve(address(permit2), type(uint256).max);
        permit2.approve(token, address(posm), type(uint160).max, type(uint48).max);
        permit2.approve(token, address(router), type(uint160).max, type(uint48).max);
        IERC20(token).approve(address(repricer), type(uint256).max);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- PositionManager helpers

    function _fullRange(PoolKey memory key) internal pure returns (int24 lo, int24 hi) {
        lo = TickMath.minUsableTick(key.tickSpacing);
        hi = TickMath.maxUsableTick(key.tickSpacing);
    }

    function _mintCalls(PoolKey memory key, uint128 liquidity, uint128 max0, uint128 max1, address to)
        internal
        view
        returns (bytes memory)
    {
        (int24 lo, int24 hi) = _fullRange(key);
        bool native = key.currency0.isAddressZero();
        bytes memory actions = native
            ? abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP))
            : abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](native ? 3 : 2);
        params[0] = abi.encode(key, lo, hi, uint256(liquidity), max0, max1, to, bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1);
        if (native) params[2] = abi.encode(key.currency0, to);
        return abi.encodeCall(IPositionManager.modifyLiquidities, (abi.encode(actions, params), block.timestamp));
    }

    /// open + seed in ONE transaction: PositionManager.multicall(initializePool, modifyLiquidities(MINT...))
    function _openAndSeed(PoolKey memory key, uint160 sqrtPriceX96, uint128 liquidity, uint256 slippageBps)
        internal
        returns (uint256 tokenId, uint256 gasUsed)
    {
        (int24 lo, int24 hi) = _fullRange(key);
        uint256 a0 = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, TickMath.getSqrtPriceAtTick(hi), liquidity, true);
        uint256 a1 = SqrtPriceMath.getAmount1Delta(TickMath.getSqrtPriceAtTick(lo), sqrtPriceX96, liquidity, true);
        uint128 max0 = uint128(a0 * (10_000 + slippageBps) / 10_000 + 1);
        uint128 max1 = uint128(a1 * (10_000 + slippageBps) / 10_000 + 1);
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IPoolInitializer_v4.initializePool, (key, sqrtPriceX96));
        calls[1] = _mintCalls(key, liquidity, max0, max1, lp);
        tokenId = posm.nextTokenId();
        uint256 value = key.currency0.isAddressZero() ? max0 : 0;
        vm.prank(lp);
        uint256 g = gasleft();
        posm.multicall{value: value}(calls);
        gasUsed = g - gasleft();
    }

    function _collect(PoolKey memory key, uint256 tokenId, address to) internal returns (uint256 got0, uint256 got1) {
        bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint256(0), uint128(0), uint128(0), bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1, to);
        uint256 b0 = key.currency0.balanceOf(to);
        uint256 b1 = key.currency1.balanceOf(to);
        vm.prank(lp);
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
        got0 = key.currency0.balanceOf(to) - b0;
        got1 = key.currency1.balanceOf(to) - b1;
    }

    function _exitDecreaseThenBurn(PoolKey memory key, uint256 tokenId, address to)
        internal
        returns (uint256 got0, uint256 got1)
    {
        uint128 liq = posm.getPositionLiquidity(tokenId);
        bytes memory actions =
            abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR), uint8(Actions.BURN_POSITION));
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(tokenId, uint256(liq), uint128(0), uint128(0), bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1, to);
        params[2] = abi.encode(tokenId, uint128(0), uint128(0), bytes(""));
        uint256 b0 = key.currency0.balanceOf(to);
        uint256 b1 = key.currency1.balanceOf(to);
        vm.prank(lp);
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
        got0 = key.currency0.balanceOf(to) - b0;
        got1 = key.currency1.balanceOf(to) - b1;
    }

    function _exitBurn(PoolKey memory key, uint256 tokenId, address to) internal returns (uint256 got0, uint256 got1) {
        bytes memory actions = abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint128(0), uint128(0), bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1, to);
        uint256 b0 = key.currency0.balanceOf(to);
        uint256 b1 = key.currency1.balanceOf(to);
        vm.prank(lp);
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
        got0 = key.currency0.balanceOf(to) - b0;
        got1 = key.currency1.balanceOf(to) - b1;
    }

    // ---------------------------------------------------------------- Universal Router swap

    function _swap(PoolKey memory key, bool zeroForOne, uint128 amountIn, address who)
        internal
        returns (uint256 out, uint256 gasUsed)
    {
        (Currency cin, Currency cout) = zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);
        bytes memory actions =
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE_ALL), uint8(Actions.TAKE_ALL));
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams({
                poolKey: key,
                zeroForOne: zeroForOne,
                amountIn: amountIn,
                amountOutMinimum: 1,
                minHopPriceX36: 0,
                hookData: bytes("")
            })
        );
        params[1] = abi.encode(cin, uint256(amountIn));
        params[2] = abi.encode(cout, uint256(1));
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(actions, params);
        uint256 before = cout.balanceOf(who);
        uint256 value = cin.isAddressZero() ? amountIn : 0;
        vm.prank(who);
        uint256 g = gasleft();
        router.execute{value: value}(abi.encodePacked(UR_V4_SWAP), inputs, block.timestamp);
        gasUsed = g - gasleft();
        out = cout.balanceOf(who) - before;
    }

    function _price(PoolKey memory key) internal view returns (uint160 p) {
        (p,,,) = pm.getSlot0(key.toId());
    }

    function _protocolFee(PoolKey memory key) internal view returns (uint24 pf) {
        (,, pf,) = pm.getSlot0(key.toId());
    }
}
