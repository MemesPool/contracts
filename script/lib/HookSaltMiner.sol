// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

/// @notice Brute-forces a CREATE2 salt so the deployed hook address carries exactly the requested
/// permission bits in its lowest 14 bits (Uniswap v4 encodes hook permissions in the address).
library HookSaltMiner {
    uint160 internal constant FLAG_MASK = Hooks.ALL_HOOK_MASK;
    uint256 internal constant MAX_LOOP = 2_000_000;

    error SaltNotFound();

    function computeAddress(address deployer, bytes32 salt, bytes32 initCodeHash) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash)))));
    }

    /// @param deployer the CREATE2 deployer (the 0x4e59 factory in production, the test contract in unit tests)
    /// @param flags the exact permission bits wanted (all other permission bits must be zero)
    /// @param initCodeHash keccak256(creationCode ++ abi.encode(constructorArgs))
    /// @param startSalt first salt to try (lets callers skip salts already taken on chain)
    function find(address deployer, uint160 flags, bytes32 initCodeHash, uint256 startSalt)
        internal
        view
        returns (address hook, bytes32 salt)
    {
        flags = flags & FLAG_MASK;
        for (uint256 i = startSalt; i < startSalt + MAX_LOOP; ++i) {
            salt = bytes32(i);
            hook = computeAddress(deployer, salt, initCodeHash);
            if (uint160(hook) & FLAG_MASK == flags && hook.code.length == 0) return (hook, salt);
        }
        revert SaltNotFound();
    }
}
