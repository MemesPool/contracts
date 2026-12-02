<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/MemesPool/brand/main/logo/lockup.svg">
    <img src="https://raw.githubusercontent.com/MemesPool/brand/main/logo/lockup-ink.svg" alt="Memes Pool" width="320">
  </picture>
</p>

<p align="center"><b>Every meme deserves a pool.</b><br>Smart contracts for fee-tier Uniswap v4 pools on graduated meme tokens.</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-e2705a"></a>
  <a href="https://github.com/MemesPool/contracts/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/MemesPool/contracts/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://elysium.kinetiq.xyz"><img alt="Chain: Elysium 99901" src="https://img.shields.io/badge/chain-Elysium%2099901-e2705a"></a>
  <a href="https://github.com/MemesPool/audits"><img alt="Internal review" src="https://img.shields.io/badge/audit-internal%20review-e2705a"></a>
</p>

<p align="center">
  <a href="https://memespool.xyz">Website</a> ·
  <a href="https://memespool.xyz/docs">Docs</a> ·
  <a href="https://x.com/memespoolHQ">X</a> ·
  <a href="https://github.com/MemesPool/protocol-spec">Spec</a> ·
  <a href="https://github.com/MemesPool/sdk">SDK</a>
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

## Deployments

Elysium mainnet, chain id 99901. Internally reviewed ([audits](https://github.com/MemesPool/audits)), no third-party audit yet.

| Contract | Address |
| --- | --- |
| `FeeTierHook` | [`0x24DB6c3058E518Df626d07A79d7707Cbd804e000`](https://elysium.kinetiq.xyz/address/0x24DB6c3058E518Df626d07A79d7707Cbd804e000) |
| `LaunchStageVerifier` | [`0xaB249c3bf80027139f5318350E9bC6d33f12D7f3`](https://elysium.kinetiq.xyz/address/0xaB249c3bf80027139f5318350E9bC6d33f12D7f3) |

`PoolRepricer` is in this repository but is not deployed. The hook is deployed through the CREATE2 factory with a mined salt, so its address ends in exactly the `beforeInitialize` flag `0x2000`. The addresses are also in [`deployments/elysium.json`](deployments/elysium.json). Both contracts are verified on [Sourcify](https://repo.sourcify.dev/99901/0x24DB6c3058E518Df626d07A79d7707Cbd804e000) (hook) and [Sourcify](https://repo.sourcify.dev/99901/0xaB249c3bf80027139f5318350E9bC6d33f12D7f3) (verifier). The official Elysium explorer sits behind a bot challenge, so verification there is pending a manual submission. A live smoke test on 2026-12-02 is recorded in [`deployments/elysium-smoketest-2026-12-02.json`](deployments/elysium-smoketest-2026-12-02.json). Check them yourself with `cast call 0x24DB6c3058E518Df626d07A79d7707Cbd804e000 "feeConfig()((uint24,uint24,uint24))" --rpc-url https://rpc.elysium.kinetiq.xyz`.

Pools use the official Uniswap v4 deployment on Elysium. See [docs/architecture.md](docs/architecture.md) for the addresses.

## Documentation

| Doc | Topic |
| --- | --- |
| [docs/architecture.md](docs/architecture.md) | Contracts, flows, the fee grid, how a pool is created and used |
| [docs/integration.md](docs/integration.md) | Open a pool, seed liquidity through `PositionManager.multicall`, add, collect and remove |
| [docs/trust-model.md](docs/trust-model.md) | What the owner can and cannot do, risks and mitigations |
| [CHANGELOG.md](CHANGELOG.md) | Release history |

The formal specification is in [protocol-spec](https://github.com/MemesPool/protocol-spec). A TypeScript library that builds every encoding in the integration guide is in [sdk](https://github.com/MemesPool/sdk).

## Repository layout

    src/FeeTierHook.sol            gating hook (beforeInitialize only) and registry views
    src/LaunchStageVerifier.sol    graduated-token check
    src/PoolRepricer.sol           optional empty-pool repricer
    src/base/Rescuable.sol         ownership and emergency withdrawals
    script/Deploy.s.sol            hook salt mining and deployment script
    deployments/elysium.json       deployed addresses
    docs/                          architecture, integration guide, trust model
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

These contracts have an internal security review, published in [MemesPool/audits](https://github.com/MemesPool/audits). There is no third-party audit yet. They are deployed on Elysium mainnet, so do not put in funds you cannot afford to lose. The tests are not a substitute for an independent audit.

To report a vulnerability, send a direct message to [@memespoolHQ](https://x.com/memespoolHQ) on X. See [SECURITY.md](SECURITY.md). Participation is governed by the [Code of Conduct](CODE_OF_CONDUCT.md), and [CONTRIBUTING.md](CONTRIBUTING.md) explains how to contribute.

## License

[MIT](LICENSE)
