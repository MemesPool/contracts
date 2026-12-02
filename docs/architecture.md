# Architecture

Memes Pool is two small contracts next to an unmodified Uniswap v4 deployment on Elysium (chain id 99901). The formal rules are in the [protocol spec](https://github.com/MemesPool/protocol-spec). This page explains how the code fits together.

The contracts have an [internal security review](https://github.com/MemesPool/audits) and no third-party audit yet.

## Contracts

| Contract | Role |
| --- | --- |
| `FeeTierHook` | Hook with the `beforeInitialize` flag only. Validates the pool key once, when the pool is created, and records the pool in an on-chain registry. After that it is never called again |
| `LaunchStageVerifier` | Decides whether a token has graduated from its launchpad, by reading the launchpad hook directly. No allowlist and no off-chain input |
| `PoolRepricer` | Optional periphery that moves an empty pool to a target price. Holds no balance between transactions. **Not deployed** |
| `Rescuable` | Abstract base of all three: `Ownable2Step`, `receive()`, `emergencyWithdrawEth`, `emergencyWithdrawERC20`, `emergencyWithdrawERC721`, and `renounceOwnership` disabled |
| `IEligibilityVerifier` | One function, `isEligible(address token) returns (bool)`, that the hook calls on its verifier |

## Chain facts

| | Address |
| --- | --- |
| `FeeTierHook` | `0x24DB6c3058E518Df626d07A79d7707Cbd804e000` |
| `LaunchStageVerifier` | `0xaB249c3bf80027139f5318350E9bC6d33f12D7f3` |
| PoolManager | `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1` |
| PositionManager | `0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518` |
| Universal Router | `0x1B341FDD55d56F8E08409A2C25DDFad93Eb03C1a` |
| StateView | `0x27eD73aE0652fdCf71d6793412A7525f32bE9dfE` |
| V4 Quoter | `0x379F556c5a748BD7Cc9baF0F7A344094Ac1814f5` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| CREATE2 factory | `0x4e59b44847b379578588920cA78FbF26c0B4956C` |
| KNTQ | `0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0` |
| MONTRA | `0x063F7Cc5339f92a5FD7BaF3D22233044FdA1F327` |
| WHYPE (not a pair asset) | `0xbA876237B0F021A6c6D852d6c26E107997cC5E81` |
| Launchpad hook | `0x6b1216A40B65c83e9c9e18a562C446697B8cf8EC` |

Libraries: Uniswap v4-core 1.0.2, v4-periphery 1.0.4, OpenZeppelin 5.7.0, solc 0.8.26, EVM cancun. `via_ir` is not needed.

## How a pool is created

```mermaid
sequenceDiagram
    participant U as Opener
    participant P as PositionManager
    participant M as PoolManager
    participant H as FeeTierHook
    participant V as LaunchStageVerifier
    U->>P: multicall(initializePool, modifyLiquidities)
    P->>M: initialize(key, sqrtPriceX96)
    M->>H: beforeInitialize(sender, key, sqrtPriceX96)
    H->>V: isEligible(token), staticcall with a gas cap
    V-->>H: true or false
    H-->>M: selector, or a named revert
    M-->>P: pool created
    P->>M: mint position, settle
```

`beforeInitialize` checks, in order: opening not paused, no dynamic fee, fee in range, fee on the grid, tick spacing equal to `fee / 50`, one side a pair asset, the other side eligible, pool not already registered. Each failure has its own custom error. The PoolManager wraps it in `WrappedError(hook, beforeInitialize.selector, error, HookCallFailed)`.

On success the hook stores a `PoolRecord` (three storage slots), appends the id to a global list and a per-token list, and emits `PoolOpened`.

## After creation

Swaps, liquidity changes and fee collection go straight through the PoolManager, using the Universal Router and the PositionManager. The hook has one permission flag and the other callbacks revert with `HookNotImplemented`, so it cannot affect swaps or liquidity.

LPs hold ordinary v4 PositionManager NFTs. There is no wrapper token, no custody and no protocol fee.

## Fee grid

Fees are in hundredths of a basis point.

| Fee | `fee` value | `tickSpacing` |
| --- | --- | --- |
| 0.3% | 3000 | 60 |
| 1.0% | 10000 | 200 |
| 2.0% | 20000 | 400 |
| 3.0% | 30000 | 600 |

Defaults: `minFee` 3000, `maxFee` 30000, `feeStep` 1000, which gives 28 tiers. `tickSpacing = fee / 50`, the Uniswap v3 ratio extended linearly. The owner can change the grid for future pools, within hard bounds: `100 <= minFee <= maxFee <= 100000`, `minFee` and `feeStep` multiples of 50, and `maxFee` on the grid. Existing pools keep their fee for life because a static fee is part of the pool key.

## Eligibility

In order: a zero address or a blocked token is never eligible. A token on the lister-managed list is eligible. A token the verifier approves is eligible. If `openMode` is on, any token is weakly eligible. `openMode` is off at deployment.

`LaunchStageVerifier.isEligible(token)` never reverts. It requires that:

1. `token.hook()` is in the verifier's owner-approved set of launch hooks.
2. `token.poolId()` and `hook.poolKey(poolId)` agree: the key hashes to the id and its hook is the launch hook.
3. `hook.poolConfig(poolId)` says the pool exists and the launched side of the pool, the currency that is not the quote, is the token.
4. The launch stage is between 2 and 4.

Every external call is a `staticcall` with a gas cap. A revert or malformed data counts as not eligible.

## Registry views

`poolCount`, `poolIdAt`, `getPoolIds(offset, limit)`, `tokenPoolCount`, `getTokenPoolIds(token, offset, limit)`, `isRegistered`, `poolRecord`, `poolKeyOf`, `buildPoolKey`, `checkKey`, `isEligible`, `isFeeAllowed`, `isPairAsset`, `feeConfig`, `pairAssets`, `listedTokens(offset, limit)`. Pages are capped at 500.

`initializer` in a record is the `sender` the PoolManager passes, which is the PositionManager when the pool is opened through it. `origin` in the event is `tx.origin`, for information only. It is never used for authorization.

## Gas

Measured on an Elysium fork at a pinned block, in the test suite:

| Operation | Gas |
| --- | --- |
| `PoolManager.initialize`, plain pool | about 34.5k |
| With `FeeTierHook`, listed token | about 185.5k |
| With `FeeTierHook`, verifier-eligible token | about 201k |
| Open and seed full range through `PositionManager.multicall` | about 470k to 555k |
| Universal Router exact-in single swap | about 82k to 99k |
| Exit (decrease, take, burn) | about 61k to 74k |

These are test measurements, not guarantees.

## Repository layout

```
src/FeeTierHook.sol            gating hook and registry views
src/LaunchStageVerifier.sol    graduated-token check
src/PoolRepricer.sol           optional empty-pool repricer
src/base/Rescuable.sol         ownership and emergency withdrawals
script/Deploy.s.sol            hook salt mining and deployment script
test/unit/                     unit and fuzz tests against a local PoolManager
test/invariant/                registry invariant campaign
test/fork/                     fork tests against the real v4 deployment
```
