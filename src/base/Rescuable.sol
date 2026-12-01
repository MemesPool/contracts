// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

abstract contract Rescuable is Ownable2Step {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error NativeTransferFailed();
    error RenounceDisabled();

    event EmergencyWithdrawEth(address indexed to, uint256 amount);
    event EmergencyWithdrawERC20(address indexed token, address indexed to, uint256 amount);
    event EmergencyWithdrawERC721(address indexed collection, uint256 indexed tokenId, address indexed to);

    constructor(address owner_) Ownable(owner_) {}

    receive() external payable {}

    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    function emergencyWithdrawEth(address payable to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert NativeTransferFailed();
        emit EmergencyWithdrawEth(to, amount);
    }

    function emergencyWithdrawERC20(address token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        IERC20(token).safeTransfer(to, amount);
        emit EmergencyWithdrawERC20(token, to, amount);
    }

    function emergencyWithdrawERC721(address collection, uint256 tokenId, address to) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        IERC721(collection).transferFrom(address(this), to, tokenId);
        emit EmergencyWithdrawERC721(collection, tokenId, to);
    }
}
