// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @dev Every test token is named TESTTEST by project rule.
contract TestToken is ERC20 {
    constructor() ERC20("TESTTEST", "TESTTEST") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract TestNft is ERC721 {
    constructor() ERC721("TESTTEST", "TESTTEST") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

/// @dev Verifier stub for unit tests. Modes: 0 = mapping answer, 1 = revert, 2 = garbage return, 3 = burn all gas.
contract MockVerifier {
    mapping(address => bool) public answer;
    uint8 public mode;

    function set(address token, bool ok) external {
        answer[token] = ok;
    }

    function setMode(uint8 m) external {
        mode = m;
    }

    function isEligible(address token) external view returns (bool) {
        if (mode == 1) revert("nope");
        if (mode == 2) {
            assembly {
                mstore(0, 7)
                return(0, 64)
            }
        }
        if (mode == 3) {
            uint256 x;
            while (gasleft() > 100) {
                x++;
            }
            return x == 0;
        }
        return answer[token];
    }
}
