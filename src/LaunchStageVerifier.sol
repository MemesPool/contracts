// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {Rescuable} from "./base/Rescuable.sol";
import {IEligibilityVerifier} from "./interfaces/IEligibilityVerifier.sol";

contract LaunchStageVerifier is IEligibilityVerifier, Rescuable {
    using EnumerableSet for EnumerableSet.AddressSet;

    bytes4 private constant SEL_HOOK = bytes4(keccak256("hook()"));
    bytes4 private constant SEL_POOL_ID = bytes4(keccak256("poolId()"));
    bytes4 private constant SEL_POOL_KEY = bytes4(keccak256("poolKey(bytes32)"));
    bytes4 private constant SEL_POOL_CONFIG = bytes4(keccak256("poolConfig(bytes32)"));

    uint256 public constant TOKEN_CALL_GAS = 30_000;
    uint256 public constant HOOK_CALL_GAS = 150_000;
    uint256 public constant CONFIG_MIN_WORDS = 12;
    uint256 public constant WORD_EXISTS = 3;
    uint256 public constant WORD_QUOTE_IS_CURRENCY0 = 4;
    uint256 public constant WORD_STAGE = 11;
    uint256 public constant MIN_STAGE = 2;
    uint256 public constant MAX_STAGE = 4;

    EnumerableSet.AddressSet private _launchHooks;

    event LaunchHookSet(address indexed hook, bool approved);

    constructor(address owner_, address[] memory launchHooks_) Rescuable(owner_) {
        for (uint256 i = 0; i < launchHooks_.length; ++i) {
            if (launchHooks_[i] == address(0)) revert ZeroAddress();
            if (_launchHooks.add(launchHooks_[i])) emit LaunchHookSet(launchHooks_[i], true);
        }
    }

    function setLaunchHook(address hook, bool approved) external onlyOwner {
        if (hook == address(0)) revert ZeroAddress();
        bool changed = approved ? _launchHooks.add(hook) : _launchHooks.remove(hook);
        if (changed) emit LaunchHookSet(hook, approved);
    }

    function isLaunchHook(address hook) external view returns (bool) {
        return _launchHooks.contains(hook);
    }

    function launchHooks() external view returns (address[] memory) {
        return _launchHooks.values();
    }

    function isEligible(address token) external view returns (bool) {
        (bool found,,, uint256 stage) = inspect(token);
        return found && stage >= MIN_STAGE && stage <= MAX_STAGE;
    }

    function inspect(address token) public view returns (bool found, address hook, bytes32 poolId, uint256 stage) {
        bool ok;
        uint256 w;
        (ok, w) = _word(token, abi.encodeWithSelector(SEL_HOOK), TOKEN_CALL_GAS);
        if (!ok || w >> 160 != 0) return (false, address(0), bytes32(0), 0);
        hook = address(SafeCast.toUint160(w));
        if (!_launchHooks.contains(hook)) return (false, address(0), bytes32(0), 0);
        (ok, w) = _word(token, abi.encodeWithSelector(SEL_POOL_ID), TOKEN_CALL_GAS);
        if (!ok) return (false, address(0), bytes32(0), 0);
        poolId = bytes32(w);

        bytes memory keyData;
        (ok, keyData) = hook.staticcall{gas: HOOK_CALL_GAS}(abi.encodeWithSelector(SEL_POOL_KEY, poolId));
        if (!ok || keyData.length != 160 || keccak256(keyData) != poolId) return (false, address(0), bytes32(0), 0);
        uint256 c0 = _at(keyData, 0);
        uint256 c1 = _at(keyData, 1);
        if (_at(keyData, 4) != uint256(uint160(hook))) return (false, address(0), bytes32(0), 0);

        bytes memory cfg;
        (ok, cfg) = hook.staticcall{gas: HOOK_CALL_GAS}(abi.encodeWithSelector(SEL_POOL_CONFIG, poolId));
        if (!ok || cfg.length < CONFIG_MIN_WORDS * 32) return (false, address(0), bytes32(0), 0);
        if (_at(cfg, WORD_EXISTS) != 1) return (false, address(0), bytes32(0), 0);
        uint256 quoteIsCurrency0 = _at(cfg, WORD_QUOTE_IS_CURRENCY0);
        if (quoteIsCurrency0 > 1) return (false, address(0), bytes32(0), 0);
        uint256 launched = quoteIsCurrency0 == 1 ? c1 : c0;
        if (launched != uint256(uint160(token))) return (false, address(0), bytes32(0), 0);
        stage = _at(cfg, WORD_STAGE);
        found = true;
    }

    function _word(address target, bytes memory data, uint256 gasCap) private view returns (bool, uint256) {
        (bool ok, bytes memory ret) = target.staticcall{gas: gasCap}(data);
        if (!ok || ret.length != 32) return (false, 0);
        return (true, _at(ret, 0));
    }

    function _at(bytes memory data, uint256 index) private pure returns (uint256 v) {
        assembly ("memory-safe") {
            v := mload(add(add(data, 32), mul(index, 32)))
        }
    }
}
