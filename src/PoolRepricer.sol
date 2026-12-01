// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Rescuable} from "./base/Rescuable.sol";

contract PoolRepricer is IUnlockCallback, Rescuable, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using SafeERC20 for IERC20;

    struct Request {
        PoolKey key;
        uint160 target;
        bool zeroForOne;
        uint128 maxAmountIn;
        address payer;
        address recipient;
        uint256 nativeValue;
    }

    IPoolManager public immutable poolManager;

    error OnlyPoolManager();
    error Expired();
    error PoolNotInitialized();
    error AlreadyAtTarget();
    error ZeroAmount();
    error UnexpectedNativeValue();
    error InsufficientNativeValue();
    error TargetNotReached();
    error UnexpectedDelta();

    event Repriced(
        PoolId indexed poolId,
        address indexed caller,
        uint160 fromSqrtPriceX96,
        uint160 toSqrtPriceX96,
        uint256 amountIn,
        uint256 amountOut
    );

    constructor(IPoolManager poolManager_, address owner_) Rescuable(owner_) {
        if (address(poolManager_) == address(0)) revert ZeroAddress();
        poolManager = poolManager_;
    }

    function reprice(
        PoolKey calldata key,
        uint160 targetSqrtPriceX96,
        uint128 maxAmountIn,
        address recipient,
        uint256 deadline
    ) external payable nonReentrant returns (uint256 amountIn, uint256 amountOut) {
        if (block.timestamp > deadline) revert Expired();
        if (recipient == address(0)) revert ZeroAddress();
        if (maxAmountIn == 0) revert ZeroAmount();
        PoolId id = key.toId();
        (uint160 current,,,) = poolManager.getSlot0(id);
        if (current == 0) revert PoolNotInitialized();
        if (current == targetSqrtPriceX96) revert AlreadyAtTarget();
        bool zeroForOne = targetSqrtPriceX96 < current;
        Currency input = zeroForOne ? key.currency0 : key.currency1;
        if (msg.value != 0 && !input.isAddressZero()) revert UnexpectedNativeValue();

        bytes memory result = poolManager.unlock(
            abi.encode(
                Request({
                    key: key,
                    target: targetSqrtPriceX96,
                    zeroForOne: zeroForOne,
                    maxAmountIn: maxAmountIn,
                    payer: msg.sender,
                    recipient: recipient,
                    nativeValue: msg.value
                })
            )
        );
        (amountIn, amountOut) = abi.decode(result, (uint256, uint256));

        if (msg.value > amountIn) {
            (bool ok,) = msg.sender.call{value: msg.value - amountIn}("");
            if (!ok) revert NativeTransferFailed();
        }
        emit Repriced(id, msg.sender, current, targetSqrtPriceX96, amountIn, amountOut);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        Request memory r = abi.decode(data, (Request));
        BalanceDelta delta = poolManager.swap(
            r.key,
            SwapParams({
                zeroForOne: r.zeroForOne, amountSpecified: -int256(uint256(r.maxAmountIn)), sqrtPriceLimitX96: r.target
            }),
            ""
        );
        (uint160 reached,,,) = poolManager.getSlot0(r.key.toId());
        if (reached != r.target) revert TargetNotReached();

        int128 d0 = delta.amount0();
        int128 d1 = delta.amount1();
        (int128 dIn, int128 dOut) = r.zeroForOne ? (d0, d1) : (d1, d0);
        if (dIn > 0 || dOut < 0) revert UnexpectedDelta();
        uint256 amountIn = SafeCast.toUint256(-int256(dIn));
        uint256 amountOut = SafeCast.toUint256(int256(dOut));
        if (amountIn > r.maxAmountIn) revert UnexpectedDelta();

        (Currency input, Currency output) =
            r.zeroForOne ? (r.key.currency0, r.key.currency1) : (r.key.currency1, r.key.currency0);
        if (amountIn != 0) {
            if (input.isAddressZero()) {
                if (r.nativeValue < amountIn) revert InsufficientNativeValue();
                poolManager.settle{value: amountIn}();
            } else {
                poolManager.sync(input);
                IERC20(Currency.unwrap(input)).safeTransferFrom(r.payer, address(poolManager), amountIn);
                poolManager.settle();
            }
        }
        if (amountOut != 0) poolManager.take(output, r.recipient, amountOut);
        return abi.encode(amountIn, amountOut);
    }
}
