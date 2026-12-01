// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {LaunchStageVerifier} from "../../src/LaunchStageVerifier.sol";
import {Rescuable} from "../../src/base/Rescuable.sol";
import {TestToken} from "../utils/TestTokens.sol";

/// @dev Mimics the launchpad hook's read surface: poolKey(bytes32) -> 5 words, poolConfig(bytes32) -> 23 words
/// (exists at word 3, quoteIsCurrency0 at word 4, stage at word 11).
contract MockLaunchHook {
    mapping(bytes32 => bytes) internal _key;
    mapping(bytes32 => uint256[23]) internal _cfg;
    bool public lie;

    function register(address c0, address c1, bool quoteIsCurrency0, uint256 stage) external returns (bytes32 id) {
        bytes memory k = abi.encode(c0, c1, uint24(0x800000), int24(200), address(this));
        id = keccak256(k);
        _key[id] = k;
        uint256[23] storage c = _cfg[id];
        c[3] = 1;
        c[4] = quoteIsCurrency0 ? 1 : 0;
        c[11] = stage;
    }

    function setWord(bytes32 id, uint256 i, uint256 v) external {
        _cfg[id][i] = v;
    }

    function setLie(bool v) external {
        lie = v;
    }

    function poolKey(bytes32 id) external view returns (bytes memory) {
        bytes memory k = _key[id];
        if (lie) k = abi.encode(address(1), address(2), uint24(0), int24(0), address(this));
        assembly {
            return(add(k, 32), mload(k))
        }
    }

    function poolConfig(bytes32 id) external view returns (uint256[23] memory) {
        return _cfg[id];
    }
}

contract MockLaunchToken is TestToken {
    address public hook;
    bytes32 public poolId;

    function set(address h, bytes32 id) external {
        hook = h;
        poolId = id;
    }
}

contract LaunchStageVerifierTest is Test {
    LaunchStageVerifier internal v;
    MockLaunchHook internal lh;
    MockLaunchToken internal token;
    address internal quote = address(0xE45A);
    address internal owner = makeAddr("owner");

    function setUp() public {
        lh = new MockLaunchHook();
        address[] memory hooks = new address[](1);
        hooks[0] = address(lh);
        v = new LaunchStageVerifier(owner, hooks);
        token = new MockLaunchToken();
    }

    function _register(uint256 stage) internal returns (bytes32 id) {
        (address c0, address c1) = address(token) < quote ? (address(token), quote) : (quote, address(token));
        id = lh.register(c0, c1, c0 == quote, stage);
        token.set(address(lh), id);
    }

    function test_stageThresholds() public {
        bytes32 id = _register(0);
        assertFalse(v.isEligible(address(token)));
        (bool found, address h, bytes32 pid, uint256 stage) = v.inspect(address(token));
        assertTrue(found);
        assertEq(h, address(lh));
        assertEq(pid, id);
        assertEq(stage, 0);
        lh.setWord(id, 11, 1);
        assertFalse(v.isEligible(address(token)), "crossed is not graduated");
        for (uint256 s = 2; s <= 4; ++s) {
            lh.setWord(id, 11, s);
            assertTrue(v.isEligible(address(token)));
        }
        lh.setWord(id, 11, 5);
        assertFalse(v.isEligible(address(token)), "unknown stage");
    }

    function test_rejectsUnapprovedHook() public {
        _register(2);
        vm.prank(owner);
        v.setLaunchHook(address(lh), false);
        assertFalse(v.isEligible(address(token)));
        assertFalse(v.isLaunchHook(address(lh)));
    }

    function test_rejectsFakeTokenPointingAtOtherPool() public {
        _register(4);
        MockLaunchToken fake = new MockLaunchToken();
        fake.set(address(lh), token.poolId());
        assertFalse(v.isEligible(address(fake)));
    }

    function test_rejectsQuoteSideImpersonation() public {
        // the quote asset of a graduated pool is not itself a launch token of that pool
        bytes32 id = _register(4);
        MockLaunchToken q = MockLaunchToken(quote);
        deployCodeTo("LaunchStageVerifier.t.sol:MockLaunchToken", quote);
        q.set(address(lh), id);
        assertFalse(v.isEligible(quote));
        assertTrue(v.isEligible(address(token)));
    }

    function test_rejectsKeyHashMismatch() public {
        _register(4);
        lh.setLie(true);
        assertFalse(v.isEligible(address(token)));
    }

    function test_rejectsNotExistsAndBadQuoteFlag() public {
        bytes32 id = _register(4);
        lh.setWord(id, 3, 0);
        assertFalse(v.isEligible(address(token)));
        lh.setWord(id, 3, 1);
        lh.setWord(id, 4, 2);
        assertFalse(v.isEligible(address(token)));
    }

    function test_rejectsNonContractsAndGarbage() public {
        assertFalse(v.isEligible(address(0)));
        assertFalse(v.isEligible(makeAddr("eoa")));
        assertFalse(v.isEligible(address(new TestToken())));
        MockLaunchToken dirty = new MockLaunchToken();
        dirty.set(address(0), bytes32(0));
        assertFalse(v.isEligible(address(dirty)));
    }

    function test_setLaunchHook_ownerOnlyAndZero() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        v.setLaunchHook(address(1), true);
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        v.setLaunchHook(address(0), true);
        vm.prank(owner);
        v.setLaunchHook(address(1), true);
        assertEq(v.launchHooks().length, 2);
    }

    function test_constructor_rejectsZeroHook() public {
        address[] memory hooks = new address[](1);
        vm.expectRevert(Rescuable.ZeroAddress.selector);
        new LaunchStageVerifier(owner, hooks);
    }

    function test_emergencyWithdraws() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(v).call{value: 1 ether}("");
        assertTrue(ok);
        TestToken t = new TestToken();
        t.mint(address(v), 5);
        vm.startPrank(owner);
        v.emergencyWithdrawEth(payable(owner), 1 ether);
        v.emergencyWithdrawERC20(address(t), owner, 5);
        vm.stopPrank();
        assertEq(owner.balance, 1 ether);
        assertEq(t.balanceOf(owner), 5);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        v.emergencyWithdrawEth(payable(address(this)), 0);
    }

    receive() external payable {}
}
