// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IEligibilityVerifier {
    function isEligible(address token) external view returns (bool);
}
