<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/lockup.svg">
    <img src=".github/assets/lockup-ink.svg" alt="memes pool" width="360">
  </picture>
</p>

<p align="center"><b>Every meme deserves a pool.</b><br>Smart contracts for fee-tier Uniswap v4 pools on migrated meme tokens.</p>

<p align="center">
  <a href="https://memespool.xyz">Website</a> ·
  <a href="https://memespool.xyz/docs">Docs</a> ·
  <a href="https://x.com/memespoolHQ">X</a> ·
  <a href="https://github.com/MemesPool/app">App</a>
</p>

---

## Overview

Memes Pool lets anyone open a trading-fee pool for a migrated meme token. The creator picks the fee, from 0.3% to 3%,
and pairs the token with HYPE, KNTQ or MONTRA. Liquidity providers earn that fee on every trade.

The AMM is plain Uniswap v4. This repository adds one small gating hook and one eligibility verifier. Nothing else sits
between traders, LPs and the PoolManager.

## Architecture

| Contract | Role |
| --- | --- |
| `FeeTierHook` | Hook that implements `beforeInitialize` only. It validates the pool key (fee tier, tick spacing, pair asset, eligible token) once, when the pool is created, and records the pool in an on-chain registry. After that it is never called again. |
| `LaunchStageVerifier` | Checks that a token has graduated from its launchpad, by reading the launchpad hook directly. No allowlist, no trusted off-chain input. |
| `PoolRepricer` | Optional periphery that moves an empty pool to a target price. It holds no balance between transactions. |
| `Rescuable` | Shared base: `Ownable2Step`, `receive()` and emergency withdrawals for ETH, ERC20 and ERC721 sent by mistake. |

How it fits together:

- Pools are standard Uniswap v4 pools. Swaps, liquidity changes and fee collection go straight through the PoolManager.
- LPs hold standard v4 PositionManager NFTs. There is no custody and no wrapper token.
- The full LP fee goes to LPs. There is no protocol fee.
- The hook uses a single permission flag, so it cannot touch swaps or liquidity.

### Fee grid

Fees run from 0.3% to 3.0% in 0.1% steps, 28 tiers in total. Tick spacing is derived from the fee:

    tickSpacing = fee / 50        (fee in hundredths of a basis point, so 3000 -> 60, 30000 -> 600)

| Fee | `fee` value | `tickSpacing` |
| --- | --- | --- |
| 0.3% | 3000 | 60 |
| 1.0% | 10000 | 200 |
| 3.0% | 30000 | 600 |

## Repository layout

    src/FeeTierHook.sol            gating hook (beforeInitialize only) and registry views
    src/LaunchStageVerifier.sol    graduated-token check
    src/PoolRepricer.sol           optional empty-pool repricer
    src/base/Rescuable.sol         ownership and emergency withdrawals
    script/Deploy.s.sol            hook salt mining and deployment script
    test/unit/                     unit and fuzz tests against a local PoolManager
    test/invariant/                registry invariant campaign
    test/fork/                     fork tests against the real v4 deployment

## Build and test

Requires [Foundry](https://book.getfoundry.sh). Dependencies are git submodules. Clone, then initialise them:

    git clone --recurse-submodules https://github.com/MemesPool/contracts
    cd contracts
    git -C lib/v4-periphery submodule update --init lib/permit2 lib/v4-core
    git -C lib/v4-periphery/lib/v4-core submodule update --init lib/solmate

    forge build                          # solc 0.8.26, cancun
    FORK_TESTS=false forge test          # offline suites only
    forge test                           # includes fork suites, needs RPC access

Fork suites read `ELYSIUM_RPC_URL` (see `.env.example`) and are skipped if the RPC is unreachable.

## Status and security

These contracts are **unaudited**. Contract addresses are **coming soon**. Do not rely on this code for real funds
until an audit is published. Found something? Open an issue or reach out on [X](https://x.com/memespoolHQ).

## License

[MIT](LICENSE)
