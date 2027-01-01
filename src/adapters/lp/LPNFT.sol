// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {ILPPortfolio} from "./interfaces/ILPPortfolio.sol";
import {LPPortfolioTypes} from "./LPPortfolioTypes.sol";

interface ILPFactoryRegistry {
    function getPair(address tokenA, address tokenB) external view returns (address pair);
}

interface ILPPoolIdentity {
    function token0() external view returns (address);
    function token1() external view returns (address);
}

contract LPNFT is ERC721, Ownable, ReentrancyGuard, ILPPortfolio {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_POSITIONS = 20;
    uint256 public constant MAX_WHITELISTED_POOLS = 20;

    bytes32 public constant SOURCE_TYPE = keccak256("LP_PORTFOLIO_V1");

    ILPFactoryRegistry public immutable factory;

    address public adapter;

    uint256 private _nextTokenId = 1;

    mapping(address account => uint256 tokenId) public override portfolioOf;

    mapping(uint256 tokenId => LPPortfolioTypes.Position[] positions) private _positions;

    mapping(uint256 tokenId => mapping(address pool => uint256 indexPlusOne)) private _positionIndexPlusOne;

    mapping(uint256 tokenId => uint64 timestamp) public override lastTransferAt;

    mapping(address pool => bool isWhitelisted) public override isPoolWhitelisted;

    address[] private _whitelistedPools;

    mapping(address pool => uint256 indexPlusOne) private _whitelistedPoolIndexPlusOne;

    mapping(uint256 tokenId => uint64 lockedUntil) private _lockedUntil;

    mapping(uint256 tokenId => mapping(bytes32 snapshotLockId => bool active)) private _snapshotLocks;

    mapping(uint256 tokenId => uint256 lockCount) public override activeSnapshotLockCount;

    error ZeroAddress();
    error InvalidFactory();
    error InvalidPool(address pool);
    error PoolNotWhitelisted(address pool);
    error InvalidAmount();
    error InvalidTokenId();
    error InvalidPositionIndex(uint256 index);
    error InvalidWhitelistIndex(uint256 index);
    error PositionNotFound(address pool);
    error InsufficientPositionAmount(uint256 available, uint256 requested);
    error TooManyPositions();
    error TooManyWhitelistedPools();
    error PortfolioLocked(uint256 tokenId, uint64 lockedUntil);
    error UnauthorizedAdapter();
    error AdapterAlreadyConfigured();
    error InvalidAdapter();
    error RecipientAlreadyHasPortfolio(address recipient);
    error RecipientHasNoPortfolio(address recipient);
    error CannotTransferAssetsToSelf();
    error PortfolioNotEmpty(uint256 tokenId);
    error PortfolioIndexInconsistent(address account, uint256 tokenId);
    error InvalidLockTimestamp();
    error TimestampOverflow();
    error ConfigurationLocked(uint64 lockedUntil);
    error InvalidSnapshotLockId();
    error SnapshotLockAlreadyActive(uint256 tokenId, bytes32 snapshotLockId);
    error SnapshotLockNotActive(uint256 tokenId, bytes32 snapshotLockId);
    error PortfolioSnapshotLocked(uint256 tokenId, uint256 activeLockCount);

    event AdapterConfigured(address indexed adapter);

    event PoolWhitelistUpdated(address indexed pool, bool isWhitelisted);

    event PortfolioCreated(address indexed owner, uint256 indexed tokenId);

    event LiquidityDeposited(
        address indexed owner,
        uint256 indexed tokenId,
        address indexed pool,
        uint256 amount,
        uint64 weightedDepositTimestamp
    );

    event LiquidityWithdrawn(address indexed owner, uint256 indexed tokenId, address indexed pool, uint256 amount);

    event ParticipationLocked(uint256 indexed tokenId, uint64 lockedUntil);

    event PortfolioAssetsTransferred(uint256 indexed tokenId, address indexed previousOwner, address indexed recipient);

    event EmptyPortfolioBurned(uint256 indexed tokenId, address indexed owner);

    event ParticipationSnapshotLockCreated(
        uint256 indexed tokenId, bytes32 indexed snapshotLockId, uint256 activeLockCount
    );

    event ParticipationSnapshotLockReleased(
        uint256 indexed tokenId, bytes32 indexed snapshotLockId, uint256 activeLockCount
    );

    modifier onlyAdapter() {
        if (msg.sender != adapter || adapter == address(0)) {
            revert UnauthorizedAdapter();
        }
        _;
    }

    constructor(address factory_) ERC721("LP Portfolio", "LPP") Ownable(msg.sender) {
        if (factory_ == address(0)) revert ZeroAddress();
        if (factory_.code.length == 0) revert InvalidFactory();

        factory = ILPFactoryRegistry(factory_);
    }

    uint64 public configurationLockedUntil;

    event ConfigurationLockExtended(uint64 lockedUntil);

    function lockConfigurationUntil(uint64 lockedUntil) external override onlyAdapter {
        if (lockedUntil <= block.timestamp) revert InvalidLockTimestamp();

        if (lockedUntil > configurationLockedUntil) {
            configurationLockedUntil = lockedUntil;
            emit ConfigurationLockExtended(lockedUntil);
        }
    }

    function _requireConfigurationUnlocked() internal view {
        if (block.timestamp < configurationLockedUntil) {
            revert ConfigurationLocked(configurationLockedUntil);
        }
    }

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    /// @notice Configures the only adapter allowed to lock participation.
    /// @dev This is intentionally a one-time configuration.
    function setAdapter(address adapter_) external onlyOwner {
        if (adapter != address(0)) revert AdapterAlreadyConfigured();
        if (adapter_ == address(0)) revert ZeroAddress();
        if (adapter_.code.length == 0) revert InvalidAdapter();

        adapter = adapter_;

        emit AdapterConfigured(adapter_);
    }

    /// @notice Adds or removes a pool from the whitelist.
    /// @dev Ownership should be transferred to Governance after deployment.
    function setPoolWhitelisted(address pool, bool isWhitelisted) external override onlyOwner {
        if (pool == address(0)) revert ZeroAddress();
        _requireConfigurationUnlocked();

        bool currentlyWhitelisted = isPoolWhitelisted[pool];

        if (currentlyWhitelisted == isWhitelisted) {
            return;
        }

        if (isWhitelisted) {
            if (!_isAuthenticPool(pool)) {
                revert InvalidPool(pool);
            }

            if (_whitelistedPools.length >= MAX_WHITELISTED_POOLS) {
                revert TooManyWhitelistedPools();
            }

            _whitelistedPools.push(pool);
            _whitelistedPoolIndexPlusOne[pool] = _whitelistedPools.length;
        } else {
            _removeWhitelistedPool(pool);
        }

        isPoolWhitelisted[pool] = isWhitelisted;

        emit PoolWhitelistUpdated(pool, isWhitelisted);
    }

    function whitelistedPoolCount() external view override returns (uint256) {
        return _whitelistedPools.length;
    }

    function whitelistedPoolAt(uint256 index) external view override returns (address) {
        if (index >= _whitelistedPools.length) {
            revert InvalidWhitelistIndex(index);
        }

        return _whitelistedPools[index];
    }

    // ---------------------------------------------------------------------
    // Participation source
    // ---------------------------------------------------------------------

    function sourceType() external pure override returns (bytes32) {
        return SOURCE_TYPE;
    }

    function portfolioOwner(uint256 tokenId) external view override returns (address) {
        return ownerOf(tokenId);
    }

    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external override onlyAdapter {
        uint256 tokenId = uint256(participationId);

        if (tokenId == 0) revert InvalidTokenId();

        // Reverts if the NFT does not exist.
        ownerOf(tokenId);

        if (lockedUntil <= block.timestamp) {
            revert InvalidLockTimestamp();
        }

        if (lockedUntil > _lockedUntil[tokenId]) {
            _lockedUntil[tokenId] = lockedUntil;
            emit ParticipationLocked(tokenId, lockedUntil);
        }
    }

    function participationLockedUntil(bytes32 participationId) external view override returns (uint64) {
        return _lockedUntil[uint256(participationId)];
    }

    /// @notice Permanently locks a portfolio for a specific participation snapshot.
    /// @dev The lock must be explicitly released by the configured adapter.
    function lockParticipationForSnapshot(bytes32 participationId, bytes32 snapshotLockId)
        external
        override
        onlyAdapter
    {
        uint256 tokenId = uint256(participationId);

        if (tokenId == 0) revert InvalidTokenId();

        ownerOf(tokenId);

        if (snapshotLockId == bytes32(0)) revert InvalidSnapshotLockId();

        if (_snapshotLocks[tokenId][snapshotLockId]) {
            revert SnapshotLockAlreadyActive(tokenId, snapshotLockId);
        }

        _snapshotLocks[tokenId][snapshotLockId] = true;

        uint256 lockCount = ++activeSnapshotLockCount[tokenId];

        emit ParticipationSnapshotLockCreated(tokenId, snapshotLockId, lockCount);
    }

    /// @notice Releases one specific participation snapshot lock.
    /// @dev Other active snapshot locks remain unaffected.
    function releaseParticipationSnapshotLock(bytes32 participationId, bytes32 snapshotLockId)
        external
        override
        onlyAdapter
    {
        uint256 tokenId = uint256(participationId);

        if (tokenId == 0) revert InvalidTokenId();

        ownerOf(tokenId);

        if (!_snapshotLocks[tokenId][snapshotLockId]) {
            revert SnapshotLockNotActive(tokenId, snapshotLockId);
        }

        delete _snapshotLocks[tokenId][snapshotLockId];

        uint256 lockCount = --activeSnapshotLockCount[tokenId];

        emit ParticipationSnapshotLockReleased(tokenId, snapshotLockId, lockCount);
    }

    // ---------------------------------------------------------------------
    // Portfolio views
    // ---------------------------------------------------------------------

    function positionCount(uint256 tokenId) external view override returns (uint256) {
        ownerOf(tokenId);
        return _positions[tokenId].length;
    }

    function positionAt(uint256 tokenId, uint256 index)
        external
        view
        override
        returns (LPPortfolioTypes.Position memory)
    {
        ownerOf(tokenId);

        if (index >= _positions[tokenId].length) {
            revert InvalidPositionIndex(index);
        }

        return _positions[tokenId][index];
    }

    // ---------------------------------------------------------------------
    // User operations
    // ---------------------------------------------------------------------

    /// @notice Deposits LP tokens into the caller's portfolio.
    /// @dev Creates a portfolio NFT if the caller does not have one.
    function depositLP(address pool, uint256 amount) external nonReentrant returns (uint256 tokenId) {
        if (amount == 0) revert InvalidAmount();

        if (!_isAuthenticPool(pool)) {
            revert InvalidPool(pool);
        }

        if (!isPoolWhitelisted[pool]) {
            revert PoolNotWhitelisted(pool);
        }

        tokenId = portfolioOf[msg.sender];

        if (tokenId == 0) {
            tokenId = _nextTokenId++;
            _mint(msg.sender, tokenId);

            emit PortfolioCreated(msg.sender, tokenId);
        } else {
            _requireUnlocked(tokenId);
        }

        IERC20(pool).safeTransferFrom(msg.sender, address(this), amount);

        uint64 currentTimestamp = _toUint64(block.timestamp);

        uint256 indexPlusOne = _positionIndexPlusOne[tokenId][pool];

        uint64 newWeightedTimestamp;

        if (indexPlusOne == 0) {
            if (_positions[tokenId].length >= MAX_POSITIONS) {
                revert TooManyPositions();
            }

            _positions[tokenId].push(
                LPPortfolioTypes.Position({pool: pool, weightedDepositTimestamp: currentTimestamp, lpAmount: amount})
            );

            _positionIndexPlusOne[tokenId][pool] = _positions[tokenId].length;

            newWeightedTimestamp = currentTimestamp;
        } else {
            LPPortfolioTypes.Position storage position = _positions[tokenId][indexPlusOne - 1];

            uint256 oldAmount = position.lpAmount;
            uint256 newAmount = oldAmount + amount;

            // Newly deposited LP has zero age.
            uint256 timestampShift = Math.mulDiv(
                uint256(currentTimestamp - position.weightedDepositTimestamp), amount, newAmount, Math.Rounding.Ceil
            );

            newWeightedTimestamp = uint64(uint256(position.weightedDepositTimestamp) + timestampShift);

            position.lpAmount = newAmount;
            position.weightedDepositTimestamp = newWeightedTimestamp;
        }

        emit LiquidityDeposited(msg.sender, tokenId, pool, amount, newWeightedTimestamp);
    }

    /// @notice Withdraws LP tokens from the caller's portfolio.
    /// @dev Withdrawals remain available even if a pool is delisted.
    function withdrawLP(uint256 tokenId, address pool, uint256 amount) external nonReentrant {
        if (amount == 0) revert InvalidAmount();

        _requirePortfolioOwner(tokenId, msg.sender);
        _requireUnlocked(tokenId);

        uint256 indexPlusOne = _positionIndexPlusOne[tokenId][pool];

        if (indexPlusOne == 0) {
            revert PositionNotFound(pool);
        }

        uint256 index = indexPlusOne - 1;

        LPPortfolioTypes.Position storage position = _positions[tokenId][index];

        uint256 available = position.lpAmount;

        if (amount > available) {
            revert InsufficientPositionAmount(available, amount);
        }

        if (amount == available) {
            _removePosition(tokenId, index);
        } else {
            position.lpAmount = available - amount;
        }

        IERC20(pool).safeTransfer(msg.sender, amount);

        emit LiquidityWithdrawn(msg.sender, tokenId, pool, amount);
    }

    /// @notice Sends every LP position to an owner who already has a portfolio.
    /// @dev The sender's NFT is burned. The recipient's portfolio is unchanged.
    function transferAssetsToPortfolioOwner(uint256 tokenId, address recipient) external nonReentrant {
        _requirePortfolioOwner(tokenId, msg.sender);
        _requireUnlocked(tokenId);

        if (recipient == msg.sender) {
            revert CannotTransferAssetsToSelf();
        }

        if (recipient == address(0)) revert ZeroAddress();

        if (portfolioOf[recipient] == 0) {
            revert RecipientHasNoPortfolio(recipient);
        }

        LPPortfolioTypes.Position[] storage positions = _positions[tokenId];

        uint256 length = positions.length;

        for (uint256 i; i < length; ++i) {
            LPPortfolioTypes.Position storage position = positions[i];

            delete _positionIndexPlusOne[tokenId][position.pool];

            IERC20(position.pool).safeTransfer(recipient, position.lpAmount);
        }

        delete _positions[tokenId];

        _burn(tokenId);

        emit PortfolioAssetsTransferred(tokenId, msg.sender, recipient);
    }

    /// @notice Burns an empty portfolio NFT.
    function burnEmptyPortfolio(uint256 tokenId) external {
        _requirePortfolioOwner(tokenId, msg.sender);
        _requireUnlocked(tokenId);

        if (_positions[tokenId].length != 0) {
            revert PortfolioNotEmpty(tokenId);
        }

        _burn(tokenId);

        emit EmptyPortfolioBurned(tokenId, msg.sender);
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _requirePortfolioOwner(uint256 tokenId, address account) internal view {
        if (ownerOf(tokenId) != account) {
            revert PortfolioIndexInconsistent(account, tokenId);
        }

        if (portfolioOf[account] != tokenId) {
            revert PortfolioIndexInconsistent(account, tokenId);
        }
    }

    function _requireUnlocked(uint256 tokenId) internal view {
        uint256 activeLockCount = activeSnapshotLockCount[tokenId];

        if (activeLockCount != 0) {
            revert PortfolioSnapshotLocked(tokenId, activeLockCount);
        }

        uint64 lockedUntil = _lockedUntil[tokenId];

        if (block.timestamp < lockedUntil) {
            revert PortfolioLocked(tokenId, lockedUntil);
        }
    }

    function _removePosition(uint256 tokenId, uint256 index) internal {
        LPPortfolioTypes.Position[] storage positions = _positions[tokenId];

        uint256 lastIndex = positions.length - 1;
        address removedPool = positions[index].pool;

        delete _positionIndexPlusOne[tokenId][removedPool];

        if (index != lastIndex) {
            LPPortfolioTypes.Position memory lastPosition = positions[lastIndex];

            positions[index] = lastPosition;

            _positionIndexPlusOne[tokenId][lastPosition.pool] = index + 1;
        }

        positions.pop();
    }

    function _removeWhitelistedPool(address pool) internal {
        uint256 indexPlusOne = _whitelistedPoolIndexPlusOne[pool];

        if (indexPlusOne == 0) {
            return;
        }

        uint256 index = indexPlusOne - 1;
        uint256 lastIndex = _whitelistedPools.length - 1;

        if (index != lastIndex) {
            address lastPool = _whitelistedPools[lastIndex];

            _whitelistedPools[index] = lastPool;
            _whitelistedPoolIndexPlusOne[lastPool] = index + 1;
        }

        _whitelistedPools.pop();

        delete _whitelistedPoolIndexPlusOne[pool];
    }

    function _isAuthenticPool(address pool) internal view returns (bool) {
        if (pool == address(0) || pool.code.length == 0) {
            return false;
        }

        try ILPPoolIdentity(pool).token0() returns (address token0_) {
            try ILPPoolIdentity(pool).token1() returns (address token1_) {
                if (token0_ == address(0) || token1_ == address(0) || token0_ == token1_) {
                    return false;
                }

                try factory.getPair(token0_, token1_) returns (address registeredPool) {
                    return registeredPool == pool;
                } catch {
                    return false;
                }
            } catch {
                return false;
            }
        } catch {
            return false;
        }
    }

    function _toUint64(uint256 value) internal pure returns (uint64) {
        if (value > type(uint64).max) revert TimestampOverflow();
        return uint64(value);
    }

    // ---------------------------------------------------------------------
    // ERC721 transfer restrictions
    // ---------------------------------------------------------------------

    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        address from = _ownerOf(tokenId);

        if (from != address(0)) {
            _requireUnlocked(tokenId);

            if (to == address(0) && _positions[tokenId].length != 0) {
                revert PortfolioNotEmpty(tokenId);
            }

            if (to != address(0) && to != from && portfolioOf[to] != 0) {
                revert RecipientAlreadyHasPortfolio(to);
            }

            if (portfolioOf[from] != tokenId) {
                revert PortfolioIndexInconsistent(from, tokenId);
            }

            // A self-transfer does not reset portfolio age.
            if (to == from) {
                return super._update(to, tokenId, auth);
            }
        } else if (to != address(0) && portfolioOf[to] != 0) {
            revert RecipientAlreadyHasPortfolio(to);
        }

        address previousOwner = super._update(to, tokenId, auth);

        if (from != address(0)) {
            delete portfolioOf[from];
        }

        if (to != address(0)) {
            portfolioOf[to] = tokenId;
            lastTransferAt[tokenId] = _toUint64(block.timestamp);
        } else {
            delete lastTransferAt[tokenId];
            delete _lockedUntil[tokenId];
        }

        return previousOwner;
    }
}
