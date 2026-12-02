# Contributing

Thanks for taking a look. The contracts are small and have only an internal review, so careful review and good tests are the most useful contributions.

## Ways to contribute

- **Review the contracts** and open an issue for anything unclear, or a test that shows a problem.
- **Add tests**, especially fuzz, invariant and fork tests.
- **Improve the docs** in `docs/`.
- **Propose a rule change** as a [MIP](https://github.com/MemesPool/mips) before writing code.
- **Report a security problem** privately. Do not open a public issue. See [SECURITY.md](SECURITY.md).

## Development

Requires [Foundry](https://book.getfoundry.sh). Dependencies are git submodules.

```sh
git clone --recurse-submodules https://github.com/MemesPool/contracts
cd contracts
git -C lib/v4-periphery submodule update --init lib/permit2 lib/v4-core
git -C lib/v4-periphery/lib/v4-core submodule update --init lib/solmate

forge build                          # solc 0.8.26, cancun
FORK_TESTS=false forge test          # offline suites only
forge test                           # includes fork suites, needs RPC access
```

Fork suites read `ELYSIUM_RPC_URL` (see `.env.example`). They are pinned to a block and skipped if the RPC is unreachable.

## Pull request process

1. Fork the repository and create a branch.
2. One topic per pull request.
3. Add or update tests. A behaviour change needs a test that fails without it.
4. Run `forge fmt`, `forge build` and the offline tests. CI runs build and the offline tests.
5. A change to a rule, an address or an admin power needs a MIP first, and every doc that mentions it must be updated.
6. A maintainer reviews. Substantive changes may need discussion in the pull request first.

## Style

- Solidity 0.8.26, EVM cancun, `forge fmt` formatting.
- Sources carry no comments. The documentation in `docs/` is where behaviour is explained.
- Errors are custom errors with their own name. One error per failed rule.
- Never use `tx.origin` for authorization.
- Plain sentences in docs. Do not use em dashes. No invented numbers.

## Code of Conduct

By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

By contributing you agree that your contribution is released under the [MIT License](LICENSE).
