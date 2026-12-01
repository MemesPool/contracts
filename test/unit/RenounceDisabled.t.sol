// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Rescuable} from "../../src/base/Rescuable.sol";

contract RescuableHarness is Rescuable {
    constructor(address o) Rescuable(o) {}
}

contract RenounceDisabledTest is Test {
    RescuableHarness internal c;
    address internal owner = address(0xA11CE);
    address internal other = address(0xB0B);

    function setUp() public {
        c = new RescuableHarness(owner);
    }

    function test_ownerCannotRenounce() public {
        vm.prank(owner);
        vm.expectRevert(Rescuable.RenounceDisabled.selector);
        c.renounceOwnership();
        assertEq(c.owner(), owner);
    }

    function test_nonOwnerRenounceRevertsUnauthorized() public {
        vm.prank(other);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, other));
        c.renounceOwnership();
    }

    function test_twoStepTransferStillWorks() public {
        vm.prank(owner);
        c.transferOwnership(other);
        assertEq(c.owner(), owner);
        vm.prank(other);
        c.acceptOwnership();
        assertEq(c.owner(), other);
    }
}
