// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Elysium mainnet (chain id 99901). Every address below was checked to have code with
/// `cast code --rpc-url https://rpc.elysium.kinetiq.xyz` (2026-12-01, block ~14.34M).
library ElysiumAddresses {
    uint256 internal constant CHAIN_ID = 99901;

    // Official Uniswap v4 deployment (same addresses the sibling Mevora project uses on this chain)
    address internal constant POOL_MANAGER = 0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1;
    address internal constant POSITION_MANAGER = 0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518;
    address internal constant UNIVERSAL_ROUTER = 0x1B341FDD55d56F8E08409A2C25DDFad93Eb03C1a;
    address internal constant STATE_VIEW = 0x27eD73aE0652fdCf71d6793412A7525f32bE9dfE;
    address internal constant V4_QUOTER = 0x379F556c5a748BD7Cc9baF0F7A344094Ac1814f5;
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant CREATE2_FACTORY = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    // PositionManager.WETH9(); symbol WHYPE, 18 decimals. Pools use native HYPE (address(0)), not WHYPE.
    address internal constant WHYPE = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;

    // Pair assets (symbol/decimals verified on chain: KNTQ 18, MONTRA 18)
    address internal constant KNTQ = 0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0;
    address internal constant MONTRA = 0x063F7Cc5339f92a5FD7BaF3D22233044FdA1F327;

    // Launchpad (read-only): address book and the launch hook every launch pool uses (`registry.hooks()`)
    address internal constant LAUNCH_REGISTRY = 0xF1E2FA75422F889e565F3142bdbf60B28dce2aa7;
    address internal constant LAUNCH_HOOK = 0x6b1216A40B65c83e9c9e18a562C446697B8cf8EC;
    address internal constant LAUNCH_FACTORY = 0x38D3ef3A06D18fA3286Fb5dEAfe611be725fcD15;
}
