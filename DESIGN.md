# Design: fee-tier pools for migrated launchpad tokens on Elysium

Status: built, tested (offline and on an Elysium fork) and **deployed on Elysium (chain id 99901) on 2026-12-01**.
`LaunchStageVerifier` is at `0xaB249c3bf80027139f5318350E9bC6d33f12D7f3` and `FeeTierHook` is at
`0x24DB6c3058E518Df626d07A79d7707Cbd804e000`. Both are verified on Sourcify and listed in
`deployments/elysium.json`. `PoolRepricer` is not deployed (see 6.2).

## 1. What it is

Anyone can open a Uniswap v4 pool for an eligible launchpad token, paired with native HYPE, KNTQ or MONTRA,
at a fee tier from 0.3% to 3%. LPs add liquidity through the standard v4 PositionManager, get a standard v4 position
NFT, and earn 100% of the LP fee. There is no protocol fee and no custody.

The AMM is plain Uniswap v4. The system adds one gating hook, which only uses `beforeInitialize`. It runs once per pool,
when the pool is created. After that the hook is never called again: swaps, adds, removes and fee collection go straight
through the PoolManager.

| Contract | Role | Deploy |
| --- | --- | --- |
| `FeeTierHook` | Gating hook (`beforeInitialize` only) plus the on-chain registry and views | CREATE2 through `0x4e59…956C`, salt mined so the address ends in exactly flag `0x2000` |
| `LaunchStageVerifier` | Trustless "is this a graduated launchpad token" check, plugged into the hook | CREATE |
| `PoolRepricer` | Optional periphery that fixes squatted empty pools (see 6.2). **Not deployed.** | CREATE |
| `Rescuable` (abstract) | Ownable2Step, `receive()`, `emergencyWithdrawEth/ERC20/ERC721` | base of all three |

Sources have no comments by design. This document is their documentation.

## 2. Chain facts (verified on chain on 2026-12-01, block ~14.34M, all addresses have code)

| | Address |
| --- | --- |
| PoolManager | `0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1` |
| PositionManager ("Uniswap v4 Positions NFT") | `0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518` |
| Universal Router | `0x1B341FDD55d56F8E08409A2C25DDFad93Eb03C1a` (V4_SWAP takes the 6-field `ExactInputSingleParams` with `minHopPriceX36`, proven on the fork) |
| StateView | `0x27eD73aE0652fdCf71d6793412A7525f32bE9dfE` |
| V4 Quoter | `0x379F556c5a748BD7Cc9baF0F7A344094Ac1814f5` |
| Permit2 | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| CREATE2 factory | `0x4e59b44847b379578588920cA78FbF26c0B4956C` |
| KNTQ | `0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0`, "Kinetiq Governance Token", 18 decimals, beacon proxy |
| MONTRA | `0x063F7Cc5339f92a5FD7BaF3D22233044FdA1F327`, "Montra", 18 decimals, EIP-1167 clone of the launch token master |
| WHYPE | `0xbA876237B0F021A6c6D852d6c26E107997cC5E81` (`PositionManager.WETH9()`, symbol WHYPE, 18 decimals). **Not** a pair asset. Pools use native HYPE (`address(0)`). A WHYPE-paired key is rejected (`NoPairAsset`), which is tested on the fork. |
| Launchpad registry | `0xF1E2FA75422F889e565F3142bdbf60B28dce2aa7` (`hooks()` = `[0x6b12…f8EC]`) |
| Launchpad hook | `0x6b1216A40B65c83e9c9e18a562C446697B8cf8EC` |
| Launchpad factory | `0x38D3ef3A06D18fA3286Fb5dEAfe611be725fcD15` (UUPS proxy, impl `0x54b5…3840`, unverified) |

Library versions: v4-periphery `dce236d` (package 1.0.4), v4-core `59d3ecf` (1.0.2),
OpenZeppelin 5.7.0, solc 0.8.26, EVM cancun. `via_ir` is not needed.

## 3. Launchpad "migration" research: yes, it can be checked on chain

There is **no migration** on this launchpad. Its docs say: "No bonding curve. No migration. The pool a token starts in is
its market for life." Every launch is a v4 pool with dynamic fee `0x800000`, tick spacing 200 and the launch hook. The
API's "migrated" is the launchpad's **graduation** milestone, which is a price line inside that same pool. Graduation is
recorded on chain, and it is permanent:

- `LaunchHook.poolConfig(poolId).stage` (`uint8`): 0 Below, 1 Crossed (not confirmed yet), 2 Graduated, 3 LpCrossed,
  4 LpActive. Docs: "Nothing steps a pool back from Graduated or LP active." The API's `graduated` equals stage 2, 3 or 4.
- Every launch token is an immutable clone that exposes `hook()` and `poolId()`.
- The hook exposes `poolKey(bytes32)` (5 words) and `poolConfig(bytes32)`. In this hook generation the layout is:
  `exists` at word 3, `quoteIsCurrency0` at word 4, `stage` at word 11.
- The launchpad hook is not a proxy. Its code cannot change. The registry only ever adds hooks.

At the pinned fork block the verifier reads MONTRA, BLOB and YTR as stage 4 (eligible) and ARTNOM and KBIRD as stage 0 (not
eligible). This matches the API.

**`LaunchStageVerifier.isEligible(token)`** is trustless and never reverts. It:
1. reads `token.hook()` (30k gas cap). The result must be in the verifier's owner-approved launch-hook set, which
   initially holds `0x6b12…f8EC`;
2. reads `token.poolId()`, then `hook.poolKey(poolId)`, and requires `keccak256(key) == poolId` and `key.hooks == hook`;
3. reads `hook.poolConfig(poolId)` and requires `exists == 1`. The launched side, which is the currency that is not the
   quote (from `quoteIsCurrency0`), must be `token`. This blocks a fake token that points at someone else's pool, and it
   blocks the quote asset, for example KNTQ or MONTRA when it is the quote of another launch;
4. requires `2 <= stage <= 4`.

Why there is an approved-hook set instead of trusting `registry.hooks()`: the docs warn that "a later hook's [layout] may
differ". A new launchpad hook generation must be reviewed and then added by the owner (`setLaunchHook`). Until it is,
tokens from that generation can still be listed manually.

Holder rewards: the launch token excludes the PoolManager from holder rewards (`custodian` / `isExcluded`). Tokens that
sit in our pools therefore earn nothing, and nothing gets stuck. LPs should know that the token side of their position
does not earn launchpad holder rewards while it is in a pool.

## 4. FeeTierHook

### 4.1 Validation in `beforeInitialize(sender, key, sqrtPriceX96)`
`msg.sender` must be the PoolManager. The checks run in this order, and each has its own error. The PoolManager wraps
the error in `CustomRevert.WrappedError(hook, beforeInitialize.selector, <error>, HookCallFailed)`.

1. `OpeningPaused`: owner pause on **new** pools. Existing pools are never affected.
2. `DynamicFeeNotAllowed`: the `0x800000` flag. Only static LP fees are allowed, so the fee in the key is the fee.
3. `FeeOutOfRange`: outside `[minFee, maxFee]`.
4. `FeeNotOnGrid`: `(fee - minFee) % feeStep != 0`.
5. `TickSpacingMismatch`: `tickSpacing != fee / 50`.
6. `NoPairAsset`: neither currency is an allowed pair asset.
7. `TokenNotEligible`: the other side is not eligible.
8. `PoolAlreadyRegistered`: belt and braces. The PoolManager would reject the duplicate anyway, because the same token,
   pair and fee always give the same key.

The checks rely on the PoolManager for currency ordering, hook address flags and tick spacing bounds. `checkKey(key)`
runs the same logic as a view, plus `WrongHook` and `CurrenciesOutOfOrder`. It returns `(ok, reason, token, pair)` so a
frontend can check a key before sending.

### 4.2 Fee grid and tick spacing (owner-configurable within hard bounds)
- Default: `minFee 3000` (0.30%), `maxFee 30000` (3.00%), `feeStep 1000` (0.10%), which gives **28 tiers**: 0.3%, 0.4%,
  … 3.0%.
- `tickSpacing = fee / 50`. This is exactly Uniswap v3's ratio (0.05% gives 10, 0.30% gives 60, 1% gives 200), extended
  linearly: 0.3% gives 60, 1% gives 200, 2% gives 400, 3% gives 600. A higher fee means a wider spacing, because those
  pools are for volatile assets.
- `setFeeConfig` requires `100 <= min <= max <= 100000` (0.01% to 10%), min and step to be multiples of 50 (so the
  spacing is an integer), and max to sit on the grid. A change only affects pools opened after it. Existing pools keep
  their fee forever, since a static fee is part of the PoolKey.
- Why 0.1% and not 0.05%: every distinct tier for the same token and pair is a separate pool, which splits liquidity.
  28 tiers is already generous. The owner can switch to 0.05% (55 tiers) with one call; this is tested.

### 4.3 Eligibility
`eligibility(token)`, in order:
1. `address(0)` or `isBlocked[token]` → **not eligible** (the block list overrides everything).
2. On the lister-managed allowlist → **eligible**.
3. The verifier (if set) says yes. The call is a `staticcall` with a 500k gas cap; a revert, garbage or out-of-gas counts
   as no → **eligible**.
4. `openMode` → **eligible (weak)**.

If both currencies are pair assets (MONTRA/KNTQ), the side with the stronger eligibility is labelled the token. A tie
labels currency1. This only affects the registry labels: MONTRA/KNTQ is labelled token MONTRA, pair KNTQ.

Roles: the **owner** controls pair assets, fee grid, verifier, openMode, listers, pause and unpause, and rescue. A
**lister** controls `setListed(tokens[], bool)` and `setBlocked(tokens[], bool)` in batches, and `pauseOpening()`. A
lister cannot unpause.

### 4.4 Registry and views
On each open the hook stores `PoolRecord {token, openedAt, fee, tickSpacing, exists, pair, initializer}` in 3 slots,
appends the id to a global list and to a per-token list, and emits
`PoolOpened(poolId, token, pair, fee, tickSpacing, sqrtPriceX96, initializer, origin)`.

Views: `poolCount`, `poolIdAt`, `getPoolIds(offset, limit)`, `tokenPoolCount`, `getTokenPoolIds(token, offset, limit)`
(pages capped at 500), `isRegistered`, `poolRecord`, `poolKeyOf(id)`, `buildPoolKey(token, pair, fee)`,
`tickSpacingForFee`, `isFeeAllowed`, `isEligible`, `checkKey`, `pairAssets`, `isListed`, `listedTokenCount`,
`listedTokens(offset, limit)`, `feeConfig`.

**What "opener" means**: `initializer` is the `sender` the PoolManager passes, meaning whoever called
`PoolManager.initialize`. When opened through `PositionManager.multicall`, that is the **PositionManager address**, not
the user (tested). `origin` in the event is `tx.origin`. It is for information only and is **never used for
authorization**. Use `origin`, or the mint recipient of the first position, if the UI wants to show who opened a pool.

### 4.5 noSelfCall
v4 skips `beforeInitialize` when the hook itself calls `initialize`. The hook never calls the PoolManager, so there is no
path that bypasses the gate. An invariant test checks that every key that was initialized is registered.

## 5. Trust model

| Owner (Ownable2Step) **can** | Owner **cannot** |
| --- | --- |
| pause and unpause **new** pool openings | stop, pause or tax swaps in existing pools (the hook has no swap or liquidity callbacks) |
| change the fee grid for **future** pools | change the fee of an existing pool (static fee, part of the key) |
| add or remove pair assets, listers, the verifier, launch hooks in the verifier, openMode | touch LP positions or pool funds: LPs hold their own PositionManager NFTs, and the hook holds no tokens |
| rescue HYPE, ERC20 or ERC721 sent **to the hook, verifier or repricer** by mistake | withdraw from the PoolManager, PositionManager or any user |

- A lister can mark a bad token eligible, but the only result is that someone can open a pool for it. No one's funds are
  at risk unless they choose to LP in that pool.
- A malicious verifier could approve wrong tokens or deny opens. It cannot move funds. It is called with a gas cap and
  `staticcall`.
- `renounceOwnership` is disabled on all three contracts (`Rescuable`). It reverts with `RenounceDisabled`, so the
  owner role cannot be dropped by accident and pair assets, grid, verifier and rescue cannot be frozen that way. Ownership
  moves only through the two-step `transferOwnership` and `acceptOwnership`.
- `PoolRepricer` holds no balance between transactions. It only moves the caller's own funds, inside the caller's
  limits.

## 6. Known risks and mitigations

### 6.1 Price and slippage at open
The opener sets the start price. The atomic multicall means the opener's own initialize and first mint land together.
`initializePool` inside `PositionManager.multicall` **swallows reverts**: it returns `type(int24).max` if the pool already
exists. If someone initialized the key first, the opener's mint runs at **their** price. The frontend must therefore
always send tight `amount0Max` / `amount1Max` (slippage) on `MINT_POSITION`. With tight maximums a squatted price makes
the mint revert with no loss. This is tested on the fork.

### 6.2 Squatting
Anyone can initialize a compliant key first at a bad price, which is a DoS on that tier. `PoolRepricer` was written to
fix this, but it is **not deployed** (`DEPLOY_REPRICER=false`, see the decision at the end of this document). The
mitigation in the live system has three parts:

- **The app's price guard.** Before opening a pool or adding liquidity, the app reads `StateView.getSlot0(poolId)`. A
  non-zero price means the pool already exists. If its price deviates from the intended price beyond a small tolerance,
  the app blocks the action and shows a message.
- **LP amount limits.** Every mint and increase passes tight `amount0Max` / `amount1Max`, so a price that moved under the
  LP makes the transaction revert with no loss (see 6.1).
- **Repair by a price-limited swap.** A squatted pool with no liquidity can be repaired without any extra contract. A swap
  against zero liquidity costs nothing, so a swap with a `sqrtPriceLimitX96` set to the target moves the price there. If
  the squatter also added dust liquidity, the swap trades through it, which is an arbitrage in the caller's favour.

`PoolRepricer` remains in the repository and is tested (offline, and on the fork against the real PoolManager), but
it is optional periphery and is not part of the deployment.

### 6.3 Other risks
- **Token behaviour**: fee-on-transfer or rebasing tokens break LP accounting in any v4 pool. Launchpad tokens have no
  transfer tax and no rebasing (docs, section "LaunchToken"). The lister must not list such tokens.
- **Low liquidity**: thin pools at 3% are easy to move. That is market risk, not a contract risk.
- **Launchpad hook upgrades**: a new hook generation is not recognised until the owner approves it in the verifier.
  The safe default is to reject.
- **Core protocol fee**: Uniswap governance could turn on a v4 protocol fee on Elysium. It is 0 on our pools at the
  pinned block (asserted on the fork). If it is ever turned on, LPs earn the fee minus that cut. This contract does not
  control it.
- **Internal review only.** The contracts have an internal security review, published at [https://github.com/MemesPool/audits](https://github.com/MemesPool/audits). It found no Critical or High issues. There is no third-party audit yet, so the usual caution applies before real money goes in.

## 7. Frontend integration notes (for later)

Addresses: section 2, plus the deployed `FeeTierHook` and `LaunchStageVerifier` (see the status line at the top and
`deployments/elysium.json`). `PoolRepricer` is not deployed.

**Build a key**: `hook.buildPoolKey(token, pair, feePips)`, or locally: sort the currencies, `fee = feePips`,
`tickSpacing = feePips / 50`, `hooks = hook`. `poolId = keccak256(abi.encode(key))`. Preflight with
`hook.checkKey(key)` and `StateView.getSlot0(poolId)`.

**Open and seed in one transaction** (`PositionManager.multicall`, `value` = HYPE side max when the pair is HYPE):
1. `initializePool(key, sqrtPriceX96)`
2. `modifyLiquidities(abi.encode(actions, params), deadline)` with actions
   `MINT_POSITION(0x02), SETTLE_PAIR(0x0d)` (+ `SWEEP(0x14)` of native to the user for HYPE pairs). Params:
   `MINT_POSITION = (key, tickLower, tickUpper, liquidity, amount0Max, amount1Max, owner, hookData="")`,
   `SETTLE_PAIR = (currency0, currency1)`, `SWEEP = (currency0 /*native*/, user)`.
   ERC20s need `token.approve(Permit2)` and `Permit2.approve(token, PositionManager, amount, expiry)`, or a Permit2
   signature through `PositionManager.permit`.
   Full range is `TickMath.minUsableTick(spacing)` to `maxUsableTick(spacing)`.

**Swap**: Universal Router `execute(0x10 /*V4_SWAP*/, [abi.encode(actions, params)], deadline)`, actions
`SWAP_EXACT_IN_SINGLE(0x06), SETTLE_ALL(0x0c), TAKE_ALL(0x0f)`.
`ExactInputSingleParams{poolKey, zeroForOne, amountIn, amountOutMinimum, minHopPriceX36: 0, hookData: ""}` must be
encoded as a single struct argument. Quote with the V4 Quoter.

**LP add, collect, remove** (PositionManager `modifyLiquidities`):
- Add: `INCREASE_LIQUIDITY(0x00) (tokenId, liquidity, amount0Max, amount1Max, "")` + `SETTLE_PAIR` (+ `SWEEP` for
  native). A second LP mints its own position with `MINT_POSITION`.
- Collect fees: `DECREASE_LIQUIDITY(0x01) (tokenId, 0, 0, 0, "")` + `TAKE_PAIR(0x11) (c0, c1, recipient)`.
- Remove: `DECREASE_LIQUIDITY(tokenId, liquidity, min0, min1, "")` + `TAKE_PAIR`. Close completely with `BURN_POSITION(0x03)`
  (tokenId, min0, min1, ""). Burning alone also removes the remaining liquidity and fees.

**Index**: `PoolOpened` from the hook, `Initialize` / `Swap` / `ModifyLiquidity` from the PoolManager, and
`FeeTierHook.getPoolIds` / `getTokenPoolIds` for listing. Each pool's state comes from StateView.

**Eligible list**: `hook.isEligible(token)` per token. The listed set is enumerable (`listedTokens`). Verifier-eligible
tokens are not enumerable on chain: use the launchpad API (`stage=graduated`) to find candidates and confirm each one
with `isEligible`.

## 8. Gas (Elysium fork, pinned block 14,343,000; Elysium base fee ~0.5 gwei)

| Operation | Gas |
| --- | --- |
| `PoolManager.initialize`, plain pool (no hook) | ~34.5k |
| … with FeeTierHook, allowlisted token | ~185.5k (hook overhead ~151k: 3 record slots + 2 list pushes + event) |
| … with FeeTierHook, verifier-eligible token | ~201k (+~16k for the verifier reads) |
| Open + seed full range, `PositionManager.multicall` (initialize + mint + settle) | ~470k–555k (first use of cold slots, NFT mint) |
| Universal Router exact-in single swap | ~82k–99k |
| Exit (decrease + take + burn, or burn + take) | ~61k–74k |
| Full deploy (verifier + hook + repricer) | ~8.0M gas total (~0.008 HYPE at 1 gwei) |

Bytecode: FeeTierHook 13.6 kB, LaunchStageVerifier 4.7 kB, PoolRepricer 6.7 kB (all well under 24 kB).

## 9. Deploy notes

`script/Deploy.s.sol` deploys the verifier (CREATE), then mines the hook salt for the 0x4e59 factory against the actual
init code, then deploys the hook and the optional repricer. Pair assets and the fee grid are constructor arguments, so
the hook is fully configured even when `OWNER != DEPLOYER`; the owner only adds listers and listings afterwards. The
hook's init code embeds `OWNER` and the verifier address, and the verifier address depends on `DEPLOYER` and its nonce.
**Any simulated hook address is therefore provisional.** The script re-mines at run time and checks for drift. The
dry run against live Elysium succeeded; its addresses were throwaway. The real deployment ran on 2026-12-01 with the
addresses given in the status line at the top.

## Decision 2026-12-01: no PoolRepricer
PoolRepricer is not deployed (DEPLOY_REPRICER=false). Squatted pools are handled in the frontend at wiring time: before opening or adding liquidity, read the pool state (StateView). If the pool already exists and its price deviates from the intended price beyond a small tolerance, block the action and show a clear message. Always pass tight amount0Max/amount1Max on mint so a moved price reverts.
