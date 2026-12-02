# Security Policy

## Status

The contracts in this repository are deployed on Elysium mainnet (chain id 99901) and have an internal security review ([MemesPool/audits](https://github.com/MemesPool/audits)) and no third-party audit yet. Security review is very welcome.

## What to report

- A way to bypass the validation in `FeeTierHook.beforeInitialize`, for example opening a pool that breaks the fee grid, tick spacing, pair asset or eligibility rules.
- A way to make `LaunchStageVerifier` approve a token that has not graduated.
- A way to move LP funds, or to stop, tax or block swaps in an existing pool.
- A way for a non-owner to use an owner or lister power.
- Any bug in `Rescuable`, `PoolRepricer` or the deployment script that could lose funds.
- Mistakes in the documentation that could mislead users about their risk.

## How to report

Please report privately. Send a direct message to [@memespoolHQ](https://x.com/memespoolHQ) on X. Do not open a public issue or pull request for a vulnerability, and do not post details before we have had a chance to respond. Do not test against live pools that other people use.

Include, as far as you can:

- A description of the problem and the affected contract and function.
- The impact you expect.
- Steps or a test that reproduce it. A Foundry test is ideal.
- Any suggested fix.

## What to expect

- We will acknowledge the report in the direct message thread.
- We will work with you to understand and confirm the issue.
- We will fix it, tell affected users, and credit you if you wish.

## Scope

In scope: `src/`, `script/` and the deployed contracts listed in the README. Out of scope: Uniswap v4 itself, the launchpad, the frontend repository and third-party tokens.

## Safe harbor

Good-faith research and responsible disclosure under this policy will not be met with legal action. Please avoid accessing other people's data or disrupting any live service.

## Bounties

There is no bounty program at this stage. Any future program will be announced on the official channels linked from the README.
