# Changelog

All notable changes are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed

- Documentation now links the internal security review in MemesPool/audits and states that there is no third-party audit yet. DESIGN.md is updated for the deployment, the disabled renounce and the unused PoolRepricer.

### Added

- Live smoke test of `FeeTierHook` on Elysium (open, mint, swap, collect, remove, burn), driver in `live/smoke.mjs`, results in `deployments/elysium-smoketest-2026-12-02.json`.
- Sourcify verification links for the hook and the verifier in `deployments/elysium.json`.

## [1.0.0] - 2026-12-01

First release. Deployed on Elysium mainnet (chain id 99901).

### Added

- `FeeTierHook`: Uniswap v4 hook with `beforeInitialize` only. Validates static fee on a grid of 0.3% to 3.0% in 0.1% steps, tick spacing `fee / 50`, a pair asset (native HYPE, KNTQ or MONTRA) and an eligible token. Records every pool in an on-chain registry and emits `PoolOpened`.
- `LaunchStageVerifier`: reads the launchpad hook on chain and accepts a token only when its pool has reached stage 2, 3 or 4.
- `PoolRepricer`: optional periphery that moves an empty pool to a target price. Not deployed.
- `Rescuable`: `Ownable2Step`, `receive()` and emergency withdrawals for stray HYPE, ERC-20 and ERC-721. Renounce is disabled.
- Deployments: `FeeTierHook` at `0x24DB6c3058E518Df626d07A79d7707Cbd804e000` and `LaunchStageVerifier` at `0xaB249c3bf80027139f5318350E9bC6d33f12D7f3`.
- Unit, fuzz, invariant and fork tests against the real Uniswap v4 deployment on Elysium.
- Deployment script with CREATE2 salt mining.
- Documentation: architecture, integration guide, trust model.
- Community files: security policy, contributing guide, code of conduct.
