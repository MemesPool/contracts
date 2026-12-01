// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {Rescuable} from "./base/Rescuable.sol";
import {IEligibilityVerifier} from "./interfaces/IEligibilityVerifier.sol";

contract FeeTierHook is IHooks, Rescuable {
    using PoolIdLibrary for PoolKey;
    using LPFeeLibrary for uint24;
    using EnumerableSet for EnumerableSet.AddressSet;

    struct PoolRecord {
        address token;
        uint40 openedAt;
        uint24 fee;
        int24 tickSpacing;
        bool exists;
        address pair;
        address initializer;
    }

    struct FeeConfig {
        uint24 minFee;
        uint24 maxFee;
        uint24 feeStep;
    }

    uint24 public constant HARD_MIN_FEE = 100;
    uint24 public constant HARD_MAX_FEE = 100_000;
    uint24 public constant TICK_SPACING_DIVISOR = 50;
    uint256 public constant VERIFIER_GAS = 500_000;
    uint256 public constant MAX_PAGE = 500;

    IPoolManager public immutable poolManager;

    uint24 public minFee;
    uint24 public maxFee;
    uint24 public feeStep;
    bool public openingPaused;
    bool public openMode;
    address public verifier;

    mapping(address => bool) public isLister;
    mapping(address => bool) public isBlocked;

    EnumerableSet.AddressSet private _pairAssets;
    EnumerableSet.AddressSet private _listedTokens;

    mapping(PoolId => PoolRecord) private _records;
    PoolId[] private _allPools;
    mapping(address => PoolId[]) private _poolsByToken;

    error OnlyPoolManager();
    error HookNotImplemented();
    error NotListerOrOwner();
    error InvalidFeeConfig();
    error OpeningPaused();
    error WrongHook();
    error CurrenciesOutOfOrder();
    error DynamicFeeNotAllowed();
    error FeeOutOfRange();
    error FeeNotOnGrid();
    error TickSpacingMismatch();
    error NoPairAsset();
    error TokenNotEligible();
    error PoolAlreadyRegistered();
    error PoolNotRegistered();
    error SameAddress();

    event PoolOpened(
        PoolId indexed poolId,
        address indexed token,
        address indexed pair,
        uint24 fee,
        int24 tickSpacing,
        uint160 sqrtPriceX96,
        address initializer,
        address origin
    );
    event FeeConfigUpdated(uint24 minFee, uint24 maxFee, uint24 feeStep);
    event OpeningPausedSet(bool paused);
    event OpenModeSet(bool enabled);
    event VerifierSet(address indexed verifier);
    event PairAssetSet(address indexed asset, bool allowed);
    event ListerSet(address indexed account, bool allowed);
    event TokenListed(address indexed token, bool listed);
    event TokenBlocked(address indexed token, bool blocked);

    modifier onlyPoolManager() {
        _checkPoolManager();
        _;
    }

    modifier onlyListerOrOwner() {
        _checkListerOrOwner();
        _;
    }

    constructor(
        IPoolManager poolManager_,
        address owner_,
        address verifier_,
        address[] memory pairAssets_,
        uint24 minFee_,
        uint24 maxFee_,
        uint24 feeStep_
    ) Rescuable(owner_) {
        if (address(poolManager_) == address(0)) revert ZeroAddress();
        poolManager = poolManager_;
        Hooks.validateHookPermissions(IHooks(address(this)), getHookPermissions());
        _setFeeConfig(minFee_, maxFee_, feeStep_);
        verifier = verifier_;
        emit VerifierSet(verifier_);
        for (uint256 i = 0; i < pairAssets_.length; ++i) {
            if (_pairAssets.add(pairAssets_[i])) emit PairAssetSet(pairAssets_[i], true);
        }
    }

    function getHookPermissions() public pure returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: false,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    function beforeInitialize(address sender, PoolKey calldata key, uint160 sqrtPriceX96)
        external
        onlyPoolManager
        returns (bytes4)
    {
        (bytes4 err, address token, address pair) = _validate(key);
        if (err != bytes4(0)) {
            assembly ("memory-safe") {
                mstore(0, err)
                revert(0, 4)
            }
        }
        PoolId id = key.toId();
        _records[id] = PoolRecord({
            token: token,
            openedAt: uint40(block.timestamp),
            fee: key.fee,
            tickSpacing: key.tickSpacing,
            exists: true,
            pair: pair,
            initializer: sender
        });
        _allPools.push(id);
        _poolsByToken[token].push(id);
        emit PoolOpened(id, token, pair, key.fee, key.tickSpacing, sqrtPriceX96, sender, tx.origin);
        return IHooks.beforeInitialize.selector;
    }

    function afterInitialize(address, PoolKey calldata, uint160, int24) external pure returns (bytes4) {
        revert HookNotImplemented();
    }

    function beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    function afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert HookNotImplemented();
    }

    function beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert HookNotImplemented();
    }

    function beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        pure
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        revert HookNotImplemented();
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        pure
        returns (bytes4, int128)
    {
        revert HookNotImplemented();
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert HookNotImplemented();
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert HookNotImplemented();
    }

    function setFeeConfig(uint24 minFee_, uint24 maxFee_, uint24 feeStep_) external onlyOwner {
        _setFeeConfig(minFee_, maxFee_, feeStep_);
    }

    function setOpeningPaused(bool paused) external onlyOwner {
        openingPaused = paused;
        emit OpeningPausedSet(paused);
    }

    function pauseOpening() external onlyListerOrOwner {
        openingPaused = true;
        emit OpeningPausedSet(true);
    }

    function setOpenMode(bool enabled) external onlyOwner {
        openMode = enabled;
        emit OpenModeSet(enabled);
    }

    function setVerifier(address verifier_) external onlyOwner {
        verifier = verifier_;
        emit VerifierSet(verifier_);
    }

    function setPairAsset(address asset, bool allowed) external onlyOwner {
        bool changed = allowed ? _pairAssets.add(asset) : _pairAssets.remove(asset);
        if (changed) emit PairAssetSet(asset, allowed);
    }

    function setLister(address account, bool allowed) external onlyOwner {
        if (account == address(0)) revert ZeroAddress();
        isLister[account] = allowed;
        emit ListerSet(account, allowed);
    }

    function setListed(address[] calldata tokens, bool listed) external onlyListerOrOwner {
        for (uint256 i = 0; i < tokens.length; ++i) {
            address t = tokens[i];
            if (t == address(0)) revert ZeroAddress();
            bool changed = listed ? _listedTokens.add(t) : _listedTokens.remove(t);
            if (changed) emit TokenListed(t, listed);
        }
    }

    function setBlocked(address[] calldata tokens, bool blocked) external onlyListerOrOwner {
        for (uint256 i = 0; i < tokens.length; ++i) {
            address t = tokens[i];
            if (t == address(0)) revert ZeroAddress();
            if (isBlocked[t] != blocked) {
                isBlocked[t] = blocked;
                emit TokenBlocked(t, blocked);
            }
        }
    }

    function feeConfig() external view returns (FeeConfig memory) {
        return FeeConfig({minFee: minFee, maxFee: maxFee, feeStep: feeStep});
    }

    function tickSpacingForFee(uint24 fee) public pure returns (int24) {
        return SafeCast.toInt24(SafeCast.toInt256(uint256(fee / TICK_SPACING_DIVISOR)));
    }

    function isFeeAllowed(uint24 fee) public view returns (bool) {
        if (fee.isDynamicFee()) return false;
        uint24 lo = minFee;
        if (fee < lo || fee > maxFee) return false;
        return (fee - lo) % feeStep == 0;
    }

    function isPairAsset(address asset) public view returns (bool) {
        return _pairAssets.contains(asset);
    }

    function pairAssets() external view returns (address[] memory) {
        return _pairAssets.values();
    }

    function isListed(address token) external view returns (bool) {
        return _listedTokens.contains(token);
    }

    function listedTokenCount() external view returns (uint256) {
        return _listedTokens.length();
    }

    function listedTokens(uint256 offset, uint256 limit) external view returns (address[] memory out) {
        uint256 n = _listedTokens.length();
        uint256 end = _pageEnd(offset, limit, n);
        out = new address[](end > offset ? end - offset : 0);
        for (uint256 i = offset; i < end; ++i) {
            out[i - offset] = _listedTokens.at(i);
        }
    }

    function isEligible(address token) public view returns (bool) {
        return _eligibility(token) != 0;
    }

    function buildPoolKey(address token, address pair, uint24 fee) public view returns (PoolKey memory key) {
        if (token == pair) revert SameAddress();
        (address c0, address c1) = token < pair ? (token, pair) : (pair, token);
        key = PoolKey({
            currency0: Currency.wrap(c0),
            currency1: Currency.wrap(c1),
            fee: fee,
            tickSpacing: tickSpacingForFee(fee),
            hooks: IHooks(address(this))
        });
    }

    function checkKey(PoolKey calldata key)
        external
        view
        returns (bool ok, bytes4 reason, address token, address pair)
    {
        if (address(key.hooks) != address(this)) {
            return (false, WrongHook.selector, address(0), address(0));
        }
        if (Currency.unwrap(key.currency0) >= Currency.unwrap(key.currency1)) {
            return (false, CurrenciesOutOfOrder.selector, address(0), address(0));
        }
        (reason, token, pair) = _validate(key);
        ok = reason == bytes4(0);
    }

    function poolCount() external view returns (uint256) {
        return _allPools.length;
    }

    function poolIdAt(uint256 index) external view returns (PoolId) {
        return _allPools[index];
    }

    function getPoolIds(uint256 offset, uint256 limit) external view returns (PoolId[] memory out) {
        uint256 end = _pageEnd(offset, limit, _allPools.length);
        out = new PoolId[](end > offset ? end - offset : 0);
        for (uint256 i = offset; i < end; ++i) {
            out[i - offset] = _allPools[i];
        }
    }

    function tokenPoolCount(address token) external view returns (uint256) {
        return _poolsByToken[token].length;
    }

    function getTokenPoolIds(address token, uint256 offset, uint256 limit) external view returns (PoolId[] memory out) {
        PoolId[] storage list = _poolsByToken[token];
        uint256 end = _pageEnd(offset, limit, list.length);
        out = new PoolId[](end > offset ? end - offset : 0);
        for (uint256 i = offset; i < end; ++i) {
            out[i - offset] = list[i];
        }
    }

    function isRegistered(PoolId id) external view returns (bool) {
        return _records[id].exists;
    }

    function poolRecord(PoolId id) external view returns (PoolRecord memory) {
        return _records[id];
    }

    function poolKeyOf(PoolId id) external view returns (PoolKey memory) {
        PoolRecord storage r = _records[id];
        if (!r.exists) revert PoolNotRegistered();
        return buildPoolKey(r.token, r.pair, r.fee);
    }

    function _validate(PoolKey memory key) internal view returns (bytes4, address, address) {
        if (openingPaused) return (OpeningPaused.selector, address(0), address(0));
        uint24 fee = key.fee;
        if (fee.isDynamicFee()) return (DynamicFeeNotAllowed.selector, address(0), address(0));
        if (fee < minFee || fee > maxFee) return (FeeOutOfRange.selector, address(0), address(0));
        if ((fee - minFee) % feeStep != 0) return (FeeNotOnGrid.selector, address(0), address(0));
        if (key.tickSpacing != tickSpacingForFee(fee)) {
            return (TickSpacingMismatch.selector, address(0), address(0));
        }
        address c0 = Currency.unwrap(key.currency0);
        address c1 = Currency.unwrap(key.currency1);
        bool p0 = _pairAssets.contains(c0);
        bool p1 = _pairAssets.contains(c1);
        if (!p0 && !p1) return (NoPairAsset.selector, address(0), address(0));
        uint8 e1 = p0 ? _eligibility(c1) : 0;
        uint8 e0 = p1 ? _eligibility(c0) : 0;
        if (e0 == 0 && e1 == 0) return (TokenNotEligible.selector, address(0), address(0));
        (address token, address pair) = e0 > e1 ? (c0, c1) : (c1, c0);
        if (_records[key.toId()].exists) return (PoolAlreadyRegistered.selector, address(0), address(0));
        return (bytes4(0), token, pair);
    }

    function _eligibility(address token) internal view returns (uint8) {
        if (token == address(0) || isBlocked[token]) return 0;
        if (_listedTokens.contains(token)) return 2;
        address v = verifier;
        if (v != address(0)) {
            (bool ok, bytes memory ret) =
                v.staticcall{gas: VERIFIER_GAS}(abi.encodeCall(IEligibilityVerifier.isEligible, (token)));
            if (ok && ret.length == 32 && abi.decode(ret, (uint256)) == 1) return 2;
        }
        return openMode ? 1 : 0;
    }

    function _setFeeConfig(uint24 minFee_, uint24 maxFee_, uint24 feeStep_) internal {
        if (
            minFee_ < HARD_MIN_FEE || maxFee_ > HARD_MAX_FEE || minFee_ > maxFee_ || feeStep_ == 0
                || minFee_ % TICK_SPACING_DIVISOR != 0 || feeStep_ % TICK_SPACING_DIVISOR != 0
                || (maxFee_ - minFee_) % feeStep_ != 0
        ) revert InvalidFeeConfig();
        minFee = minFee_;
        maxFee = maxFee_;
        feeStep = feeStep_;
        emit FeeConfigUpdated(minFee_, maxFee_, feeStep_);
    }

    function _checkPoolManager() private view {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
    }

    function _checkListerOrOwner() private view {
        if (!isLister[msg.sender] && msg.sender != owner()) revert NotListerOrOwner();
    }

    function _pageEnd(uint256 offset, uint256 limit, uint256 n) private pure returns (uint256) {
        if (limit > MAX_PAGE) limit = MAX_PAGE;
        if (offset >= n) return offset;
        uint256 end = offset + limit;
        return end > n ? n : end;
    }
}
