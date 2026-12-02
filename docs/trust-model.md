# Trust model

What you trust when you use a Memes Pool pool, what the admin can and cannot do, and what can go wrong. The contracts have an [internal security review](https://github.com/MemesPool/audits) and no third-party audit yet.

## Roles

| Role | At deployment |
| --- | --- |
| Owner (`Ownable2Step`) | A single externally owned account. No multisig, no timelock |
| Lister | The same account |

## Owner powers and limits

| The owner can | The owner cannot |
| --- | --- |
| Pause and unpause **new** pool openings | Stop, pause or tax swaps in existing pools. The hook has no swap or liquidity callbacks |
| Change the fee grid for **future** pools, within hard bounds | Change the fee of an existing pool. A static fee is part of the key |
| Add or remove pair assets, listers, the verifier and `openMode` for **future** pools | Touch LP positions or pool funds. LPs hold their own PositionManager NFTs |
| Approve launch hooks in the verifier | Withdraw from the PoolManager, the PositionManager or any user |
| Rescue HYPE, ERC-20 or ERC-721 sent **to the hook, verifier or repricer** by mistake | Renounce ownership. `renounceOwnership` reverts with `RenounceDisabled` |

Ownership changes are two-step: the new owner must call `acceptOwnership`.

A lister can list and block tokens in batches and pause opening. A lister cannot unpause, change the grid, change pair assets or rescue funds.

A lister who lists a bad token has one effect: someone can open a pool for it. No one's funds are at risk unless they choose to provide liquidity in that pool.

A malicious verifier could approve wrong tokens or deny opens. It cannot move funds, because the hook calls it with `staticcall` and a gas cap.

## What the hook proves, and what it does not

The hook proves a pool was valid when it was created: static fee on the grid, matching tick spacing, a pair asset on one side, an eligible token on the other. It does not vouch for the price, the liquidity or the token itself.

## Risks and mitigations

| Risk | Mitigation |
| --- | --- |
| **Price at open.** The opener sets the start price. If the pool already exists, `initializePool` inside `multicall` swallows the revert and the mint runs at the other party's price | Always pass tight `amount0Max` and `amount1Max` on `MINT_POSITION`. A moved price makes the mint revert with no loss. Covered by a fork test |
| **Squatting.** Anyone can initialize a valid key first at a bad price | Read the pool with StateView `getSlot0` before opening or adding liquidity. If the price is far from the intended one, do not proceed. The frontend blocks squatted and off-market pools. `PoolRepricer` exists but is not deployed |
| **Token behaviour.** Fee-on-transfer and rebasing tokens break accounting in any v4 pool | Launchpad tokens are documented as having neither. Listers must not list such tokens |
| **Low liquidity.** A thin pool at a high fee is easy to move | This is market risk. Check depth before you provide liquidity |
| **Launchpad hook upgrades.** A new hook generation may lay out its data differently | The verifier rejects any hook the owner has not approved. The safe default is to reject |
| **Uniswap protocol fee.** Uniswap governance controls a v4 protocol fee on pools | The fork tests assert it is zero at the pinned test block. Memes Pool does not control it. If it is turned on, LPs earn the fee minus that share |
| **Launchpad holder rewards.** The launchpad token excludes the PoolManager from holder rewards | The token side of a position earns no holder rewards while it is in a pool. Nothing gets stuck |
| **Owner key.** One account holds every admin power | It cannot touch existing pools or LP funds. It could pause new pools, change rules for future pools or list bad tokens. A multisig is a possible future change |
| **Bugs.** The code has an internal review only, no third-party audit | Unit, fuzz, invariant and fork tests exist. They are not an audit |

## Verify, do not trust

Everything above can be checked on chain. Read `owner()`, `feeConfig()`, `pairAssets()`, `openMode()`, `openingPaused()` and `verifier()` on the hook, and compare the deployed bytecode with a build of this repository.

## Reporting a vulnerability

Send a direct message to [@memespoolHQ](https://x.com/memespoolHQ) on X. See [SECURITY.md](../SECURITY.md).
