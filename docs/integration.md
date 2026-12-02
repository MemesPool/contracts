# Integration guide

How to open a pool, seed it with liquidity, and manage a position, using the Uniswap v4 PositionManager on Elysium. The contracts have an [internal security review](https://github.com/MemesPool/audits) and no third-party audit yet. Check every transaction before you sign it.

Addresses are in [architecture.md](architecture.md). The [SDK](https://github.com/MemesPool/sdk) builds all of the encodings below, and the Foundry fork tests (`test/fork/ForkBase.sol`) run them against the real deployment.

## 1. Build the pool key

```
currency0 = lower address of (token, pair)      // native HYPE is address(0), so it is always currency0
currency1 = higher address
fee       = fee in pips, 3000 to 30000 in steps of 1000
tickSpacing = fee / 50
hooks     = FeeTierHook
poolId    = keccak256(abi.encode(key))
```

On chain, `FeeTierHook.buildPoolKey(token, pair, fee)` returns the sorted key. With the SDK:

```ts
import { buildPoolKey, getPoolId, MONTRA, NATIVE_HYPE } from "@memespool/sdk";

const key = buildPoolKey(MONTRA, NATIVE_HYPE, 10_000); // 1% tier
const poolId = getPoolId(key);
```

## 2. Preflight

Do these before any transaction.

1. **Validate the key.** `FeeTierHook.checkKey(key)` returns `(ok, reason, token, pair)`. If `ok` is false, `reason` is the selector of the error the hook would raise.
2. **Check eligibility.** `FeeTierHook.isEligible(token)`.
3. **Read the pool.** `StateView.getSlot0(poolId)`. A non-zero `sqrtPriceX96` means the pool exists. If it exists and the price is far from the price you intend, stop. Someone may have squatted the tier. Do not add liquidity at a bad price.

## 3. Open and seed in one transaction

`PositionManager.multicall` runs both steps atomically:

```
posm.multicall{ value: native ? amount0Max : 0 }([
  abi.encodeCall(IPoolInitializer_v4.initializePool, (key, sqrtPriceX96)),
  abi.encodeCall(IPositionManager.modifyLiquidities, (abi.encode(actions, params), deadline))
])
```

Actions and parameters for a mint:

```solidity
bytes memory actions = native
    ? abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP))
    : abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));

bytes[] memory params = new bytes[](native ? 3 : 2);
params[0] = abi.encode(key, tickLower, tickUpper, uint256(liquidity), amount0Max, amount1Max, owner, bytes(""));
params[1] = abi.encode(key.currency0, key.currency1);                 // SETTLE_PAIR
if (native) params[2] = abi.encode(key.currency0, owner);              // SWEEP leftover HYPE
```

| Action | Code |
| --- | --- |
| `INCREASE_LIQUIDITY` | `0x00` |
| `DECREASE_LIQUIDITY` | `0x01` |
| `MINT_POSITION` | `0x02` |
| `BURN_POSITION` | `0x03` |
| `SETTLE_PAIR` | `0x0d` |
| `TAKE_PAIR` | `0x11` |
| `SWEEP` | `0x14` |

Full range is `TickMath.minUsableTick(tickSpacing)` to `TickMath.maxUsableTick(tickSpacing)`.

### Always use tight maximums

`initializePool` inside `multicall` **does not revert** if the pool already exists. It returns `type(int24).max` and the mint runs at the existing price. The only protection is `amount0Max` and `amount1Max`. Compute the exact amounts for your liquidity at your intended price, round up, and add a small margin. If someone moved the price, the mint reverts and you lose nothing. This is covered by a fork test.

The SDK helper does this for you:

```ts
import { buildOpenAndSeed, fullRangeTicks, getMintAmountsMax, getSqrtPriceAtTick, sqrtPriceForOpen } from "@memespool/sdk";

const sqrtPriceX96 = sqrtPriceForOpen({ token: MONTRA, pair: NATIVE_HYPE, pricePerToken: "0.001" });
const { tickLower, tickUpper } = fullRangeTicks(key.tickSpacing);
const max = getMintAmountsMax(sqrtPriceX96, getSqrtPriceAtTick(tickLower), getSqrtPriceAtTick(tickUpper), liquidity, 50);

const tx = buildOpenAndSeed({
  poolKey: key, sqrtPriceX96, tickLower, tickUpper, liquidity,
  amount0Max: max.amount0, amount1Max: max.amount1,
  recipient: user, deadline,
});
```

### ERC-20 approvals

The PositionManager pulls ERC-20 funds through Permit2. For each ERC-20 side:

```
token.approve(PERMIT2, amount)
permit2.approve(token, POSITION_MANAGER, amount, expiry)
```

or use a Permit2 signature through `PositionManager.permit`. Native HYPE is attached as `value`.

### Who is the opener

When a pool is opened through `PositionManager.multicall`, the `initializer` in the registry is the PositionManager address, not the user. To show who opened a pool, use `origin` from the `PoolOpened` event, or the owner of the first position.

## 4. Add liquidity

Add to an existing position with `INCREASE_LIQUIDITY` followed by `SETTLE_PAIR`, plus `SWEEP` for a HYPE pair:

```solidity
params[0] = abi.encode(tokenId, uint256(liquidity), amount0Max, amount1Max, bytes(""));
params[1] = abi.encode(key.currency0, key.currency1);
// native pair: params[2] = abi.encode(key.currency0, owner);
```

A different account opens its own position with `MINT_POSITION`. Check the live price first and keep the maximums tight.

## 5. Collect fees

Decrease by zero, then take:

```solidity
bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
params[0] = abi.encode(tokenId, uint256(0), uint128(0), uint128(0), bytes(""));
params[1] = abi.encode(key.currency0, key.currency1, recipient);
```

The LP earns the whole pool fee. There is no protocol fee in Memes Pool.

## 6. Remove liquidity and close

Remove part of a position:

```solidity
// DECREASE_LIQUIDITY, TAKE_PAIR
params[0] = abi.encode(tokenId, uint256(liquidity), amount0Min, amount1Min, bytes(""));
params[1] = abi.encode(key.currency0, key.currency1, recipient);
```

Close completely with `BURN_POSITION` followed by `TAKE_PAIR`:

```solidity
// BURN_POSITION, TAKE_PAIR
params[0] = abi.encode(tokenId, uint128(0), uint128(0), bytes(""));
params[1] = abi.encode(key.currency0, key.currency1, recipient);
```

Burning on its own also removes the remaining liquidity and pays owed fees. The sequence `DECREASE_LIQUIDITY`, `TAKE_PAIR`, `BURN_POSITION` works too.

## 7. Swap

Swaps use the Universal Router: `execute(abi.encodePacked(uint8(0x10)), inputs, deadline)`, where `0x10` is `V4_SWAP`, with the actions `SWAP_EXACT_IN_SINGLE (0x06)`, `SETTLE_ALL (0x0c)` and `TAKE_ALL (0x0f)`.

`ExactInputSingleParams` is `{ poolKey, zeroForOne, amountIn, amountOutMinimum, minHopPriceX36, hookData }`. On Elysium it has the six fields including `minHopPriceX36` (use 0 for none), and it MUST be encoded as one struct argument. Attach `amountIn` as `value` when the input is native HYPE. Quote with the V4 Quoter.

## 8. Index

- `PoolOpened` from the hook, for the list of pools.
- `Initialize`, `Swap` and `ModifyLiquidity` from the PoolManager.
- `FeeTierHook.getPoolIds(offset, limit)` and `getTokenPoolIds(token, offset, limit)` for listing, capped at 500 per page.
- `StateView` for the price, tick and liquidity of each pool.

Verifier-eligible tokens are not enumerable on chain. Use the launchpad's own listing to find candidates and confirm each token with `FeeTierHook.isEligible`.

## Errors you may see

| Error | Meaning |
| --- | --- |
| `OpeningPaused` | The owner paused new pools |
| `DynamicFeeNotAllowed` | The dynamic fee flag is set |
| `FeeOutOfRange` | Fee below `minFee` or above `maxFee` |
| `FeeNotOnGrid` | Fee is not `minFee` plus a multiple of `feeStep` |
| `TickSpacingMismatch` | Tick spacing is not `fee / 50` |
| `NoPairAsset` | Neither side is HYPE, KNTQ or MONTRA. WHYPE is not a pair asset |
| `TokenNotEligible` | The token has not graduated and is not listed |
| `PoolAlreadyRegistered` | The pool already exists |

The PoolManager wraps these in `WrappedError(hook, beforeInitialize.selector, error, HookCallFailed)`.
