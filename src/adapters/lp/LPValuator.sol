// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {ILPPortfolio} from "./interfaces/ILPPortfolio.sol";
import {ILPValuator} from "./interfaces/ILPValuator.sol";

interface IAggregatorV3PriceFeed {
    function decimals() external view returns (uint8);

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface ILPPoolReserves {
    function token0() external view returns (address);
    function token1() external view returns (address);

    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}

contract LPValuator is Ownable, ILPValuator {
    uint256 public constant MAX_SNAPSHOT_POOLS = 20;
    uint256 public constant USD_PRECISION = 1e18;

    struct AssetConfig {
        address priceFeed;
        uint32 maxStaleness;
        uint8 tokenDecimals;
        uint8 feedDecimals;
        bool enabled;
    }

    struct PriceSnapshot {
        uint256 priceUsd;
        uint80 roundId;
        uint64 updatedAt;
        bool exists;
    }

    struct PoolSnapshot {
        address token0;
        address token1;
        uint112 reserve0;
        uint112 reserve1;
        uint256 totalSupply;
        uint8 token0Decimals;
        uint8 token1Decimals;
        bool exists;
    }

    struct SnapshotMetadata {
        uint64 createdAt;
        uint256 blockNumber;
        uint32 poolCount;
        bytes32 configurationSnapshotId;
        bool exists;
    }

    struct PoolConfigurationSnapshot {
        address token0;
        address token1;
        bool exists;
    }

    struct ConfigurationSnapshotMetadata {
        uint64 createdAt;
        uint256 blockNumber;
        uint32 poolCount;
        address creator;
        bool consumed;
        bool exists;
    }

    ILPPortfolio public immutable portfolio;
    address public snapshotCreator;

    uint256 private _snapshotNonce;

    uint256 private _configurationSnapshotNonce;

    mapping(bytes32 configurationSnapshotId => ConfigurationSnapshotMetadata metadata) private _configurationSnapshots;

    mapping(bytes32 configurationSnapshotId => address[] pools) private _configurationPools;

    mapping(bytes32 configurationSnapshotId => mapping(address pool => PoolConfigurationSnapshot configuration)) private
        _configurationPoolSnapshots;

    mapping(bytes32 configurationSnapshotId => mapping(address token => AssetConfig configuration)) private
        _configurationAssetSnapshots;

    mapping(address token => AssetConfig config) public assetConfigs;

    mapping(bytes32 snapshotId => SnapshotMetadata metadata) private _snapshots;

    mapping(bytes32 snapshotId => mapping(address token => PriceSnapshot)) private _priceSnapshots;

    mapping(bytes32 snapshotId => mapping(address pool => PoolSnapshot)) private _poolSnapshots;

    error ZeroAddress();
    error InvalidPortfolio();
    error InvalidAsset(address token);
    error InvalidPriceFeed(address feed);
    error InvalidStaleness();
    error UnsupportedTokenDecimals(uint8 decimals);
    error UnsupportedFeedDecimals(uint8 decimals);
    error AssetNotConfigured(address token);
    error InvalidFeedPrice(address token);
    error StalePriceFeed(address token, uint256 updatedAt, uint256 maxStaleness);
    error InvalidFeedTimestamp(address token);
    error InvalidSnapshotPoolCount(uint256 count);
    error PoolNotWhitelisted(address pool);
    error InvalidPool(address pool);
    error SnapshotNotFound(bytes32 snapshotId);
    error PoolNotInSnapshot(address pool);
    error LPAmountExceedsSupply(uint256 amount, uint256 totalSupply);
    error SnapshotAlreadyExists(bytes32 snapshotId);
    error TimestampOverflow();
    error InvalidFeedRound(address token, uint80 roundId, uint80 answeredInRound);
    error InvalidSnapshotCreator(address creator);
    error UnauthorizedSnapshotCreator();
    error ConfigurationSnapshotNotFound(bytes32 configurationSnapshotId);
    error ConfigurationSnapshotAlreadyConsumed(bytes32 configurationSnapshotId);

    event AssetConfigUpdated(
        address indexed token, address indexed priceFeed, uint32 maxStaleness, uint8 tokenDecimals, uint8 feedDecimals
    );

    event PriceSnapshotted(
        bytes32 indexed snapshotId, address indexed token, uint256 priceUsd, uint80 roundId, uint64 updatedAt
    );

    event PoolSnapshotted(
        bytes32 indexed snapshotId,
        address indexed pool,
        address token0,
        address token1,
        uint112 reserve0,
        uint112 reserve1,
        uint256 totalSupply
    );

    event SnapshotCreatorUpdated(address indexed previousCreator, address indexed newCreator);

    event SnapshotCreated(bytes32 indexed snapshotId, uint64 createdAt, uint256 blockNumber, uint32 poolCount);

    constructor(address portfolio_) Ownable(msg.sender) {
        if (portfolio_ == address(0)) revert ZeroAddress();
        if (portfolio_.code.length == 0) revert InvalidPortfolio();

        portfolio = ILPPortfolio(portfolio_);
    }

    uint64 public configurationLockedUntil;

    error ConfigurationLocked(uint64 lockedUntil);
    error InvalidConfigurationLockTimestamp();

    event ConfigurationLockExtended(uint64 lockedUntil);

    event ConfigurationSnapshotCreated(
        bytes32 indexed configurationSnapshotId, uint64 createdAt, uint256 blockNumber, uint32 poolCount
    );

    function lockConfigurationUntil(uint64 lockedUntil) external override onlySnapshotCreator {
        if (lockedUntil <= block.timestamp) {
            revert InvalidConfigurationLockTimestamp();
        }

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

    /// @notice Configures the authorized snapshot creator.
    /// @dev Only the owner may assign or replace the snapshot creator.
    function setSnapshotCreator(address newSnapshotCreator) external onlyOwner {
        if (newSnapshotCreator == address(0) || newSnapshotCreator.code.length == 0) {
            revert InvalidSnapshotCreator(newSnapshotCreator);
        }
        _requireConfigurationUnlocked();

        address previousCreator = snapshotCreator;
        snapshotCreator = newSnapshotCreator;

        emit SnapshotCreatorUpdated(previousCreator, newSnapshotCreator);
    }

    modifier onlySnapshotCreator() {
        if (msg.sender != snapshotCreator) {
            revert UnauthorizedSnapshotCreator();
        }
        _;
    }

    // ---------------------------------------------------------------------
    // Asset configuration
    // ---------------------------------------------------------------------

    /// @notice Configures a supported asset and its USD price feed.
    /// @dev Configure only WETH and explicitly trusted stablecoins.
    ///      Existing snapshots are not affected by configuration updates.
    function setAssetConfig(address token, address priceFeed, uint32 maxStaleness) external onlyOwner {
        if (token == address(0)) revert ZeroAddress();
        if (token.code.length == 0) revert InvalidAsset(token);
        _requireConfigurationUnlocked();
        if (priceFeed == address(0) || priceFeed.code.length == 0) {
            revert InvalidPriceFeed(priceFeed);
        }

        if (maxStaleness == 0) revert InvalidStaleness();

        uint8 tokenDecimals;

        try IERC20Metadata(token).decimals() returns (uint8 value) {
            tokenDecimals = value;
        } catch {
            revert InvalidAsset(token);
        }

        if (tokenDecimals > 18) {
            revert UnsupportedTokenDecimals(tokenDecimals);
        }

        uint8 feedDecimals;

        try IAggregatorV3PriceFeed(priceFeed).decimals() returns (uint8 value) {
            feedDecimals = value;
        } catch {
            revert InvalidPriceFeed(priceFeed);
        }

        if (feedDecimals > 36) {
            revert UnsupportedFeedDecimals(feedDecimals);
        }

        assetConfigs[token] = AssetConfig({
            priceFeed: priceFeed,
            maxStaleness: maxStaleness,
            tokenDecimals: tokenDecimals,
            feedDecimals: feedDecimals,
            enabled: true
        });

        emit AssetConfigUpdated(token, priceFeed, maxStaleness, tokenDecimals, feedDecimals);
    }

    function _snapshotAsset(bytes32 snapshotId, address token, AssetConfig memory config) internal {
        if (_priceSnapshots[snapshotId][token].exists) {
            return;
        }

        (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound) =
            IAggregatorV3PriceFeed(config.priceFeed).latestRoundData();

        if (roundId == 0 || answeredInRound < roundId) {
            revert InvalidFeedRound(token, roundId, answeredInRound);
        }

        if (startedAt == 0 || startedAt > updatedAt || updatedAt > block.timestamp) {
            revert InvalidFeedTimestamp(token);
        }

        if (answer <= 0) {
            revert InvalidFeedPrice(token);
        }

        if (updatedAt == 0 || updatedAt > block.timestamp) {
            revert InvalidFeedTimestamp(token);
        }

        if (block.timestamp - updatedAt > config.maxStaleness) {
            revert StalePriceFeed(token, updatedAt, config.maxStaleness);
        }

        uint256 feedScale = 10 ** uint256(config.feedDecimals);

        uint256 normalizedPrice = Math.mulDiv(uint256(answer), USD_PRECISION, feedScale);

        if (normalizedPrice == 0) {
            revert InvalidFeedPrice(token);
        }

        uint64 updatedAt64 = _toUint64(updatedAt);

        _priceSnapshots[snapshotId][token] =
            PriceSnapshot({priceUsd: normalizedPrice, roundId: roundId, updatedAt: updatedAt64, exists: true});

        emit PriceSnapshotted(snapshotId, token, normalizedPrice, roundId, updatedAt64);
    }

    // ---------------------------------------------------------------------
    // Snapshot creation
    // ---------------------------------------------------------------------

    // ---------------------------------------------------------------------
    // Configuration snapshots
    // ---------------------------------------------------------------------

    /// @notice Captures the current whitelist and asset configuration.
    /// @dev Feed addresses are frozen, but feed prices are read later.
    function createConfigurationSnapshot()
        external
        override
        onlySnapshotCreator
        returns (bytes32 configurationSnapshotId)
    {
        return _createConfigurationSnapshot();
    }

    function _createConfigurationSnapshot() internal returns (bytes32 configurationSnapshotId) {
        uint256 poolCount = portfolio.whitelistedPoolCount();

        if (poolCount == 0 || poolCount > MAX_SNAPSHOT_POOLS) {
            revert InvalidSnapshotPoolCount(poolCount);
        }

        uint256 nonce = ++_configurationSnapshotNonce;

        configurationSnapshotId = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                keccak256("TWILIGHT_LP_CONFIGURATION"),
                nonce,
                block.number,
                block.timestamp
            )
        );

        if (_configurationSnapshots[configurationSnapshotId].exists) {
            revert SnapshotAlreadyExists(configurationSnapshotId);
        }

        uint64 createdAt = _toUint64(block.timestamp);

        _configurationSnapshots[configurationSnapshotId] = ConfigurationSnapshotMetadata({
            createdAt: createdAt,
            blockNumber: block.number,
            poolCount: uint32(poolCount),
            creator: msg.sender,
            consumed: false,
            exists: true
        });

        for (uint256 i; i < poolCount; ++i) {
            address pool = portfolio.whitelistedPoolAt(i);

            if (!portfolio.isPoolWhitelisted(pool)) {
                revert PoolNotWhitelisted(pool);
            }

            if (pool == address(0) || pool.code.length == 0) {
                revert InvalidPool(pool);
            }

            address token0 = ILPPoolReserves(pool).token0();
            address token1 = ILPPoolReserves(pool).token1();

            if (token0 == address(0) || token1 == address(0) || token0 == token1) {
                revert InvalidPool(pool);
            }

            AssetConfig memory config0 = assetConfigs[token0];
            AssetConfig memory config1 = assetConfigs[token1];

            if (!config0.enabled) {
                revert AssetNotConfigured(token0);
            }

            if (!config1.enabled) {
                revert AssetNotConfigured(token1);
            }

            _configurationPools[configurationSnapshotId].push(pool);

            _configurationPoolSnapshots[configurationSnapshotId][pool] =
                PoolConfigurationSnapshot({token0: token0, token1: token1, exists: true});

            _configurationAssetSnapshots[configurationSnapshotId][token0] = config0;
            _configurationAssetSnapshots[configurationSnapshotId][token1] = config1;
        }

        emit ConfigurationSnapshotCreated(configurationSnapshotId, createdAt, block.number, uint32(poolCount));
    }

    function configurationSnapshotExists(bytes32 configurationSnapshotId) external view override returns (bool) {
        return _configurationSnapshots[configurationSnapshotId].exists;
    }

    function getConfigurationSnapshotMetadata(bytes32 configurationSnapshotId)
        external
        view
        returns (ConfigurationSnapshotMetadata memory)
    {
        if (!_configurationSnapshots[configurationSnapshotId].exists) {
            revert ConfigurationSnapshotNotFound(configurationSnapshotId);
        }

        return _configurationSnapshots[configurationSnapshotId];
    }

    function getConfigurationPoolSnapshot(bytes32 configurationSnapshotId, address pool)
        external
        view
        returns (PoolConfigurationSnapshot memory)
    {
        if (!_configurationSnapshots[configurationSnapshotId].exists) {
            revert ConfigurationSnapshotNotFound(configurationSnapshotId);
        }

        PoolConfigurationSnapshot memory configuration = _configurationPoolSnapshots[configurationSnapshotId][pool];

        if (!configuration.exists) {
            revert PoolNotInSnapshot(pool);
        }

        return configuration;
    }

    // ---------------------------------------------------------------------
    // Valuation snapshot creation
    // ---------------------------------------------------------------------

    /// @notice Creates a valuation snapshot using a frozen configuration.
    /// @dev Prices, reserves and totalSupply are captured at this call.
    /// @notice Creates a valuation snapshot using the current configuration.
    /// @dev Retained for PreDAO and existing integrations.
    function _createSnapshot(bytes32 configurationSnapshotId) internal returns (bytes32 snapshotId) {
        ConfigurationSnapshotMetadata storage configuration = _configurationSnapshots[configurationSnapshotId];

        if (!configuration.exists) {
            revert ConfigurationSnapshotNotFound(configurationSnapshotId);
        }

        if (configuration.creator != msg.sender) {
            revert UnauthorizedSnapshotCreator();
        }

        if (configuration.consumed) {
            revert ConfigurationSnapshotAlreadyConsumed(configurationSnapshotId);
        }

        configuration.consumed = true;

        uint256 poolCount = configuration.poolCount;

        uint256 nonce = ++_snapshotNonce;

        snapshotId = keccak256(abi.encode(block.chainid, address(this), nonce, block.number, block.timestamp));

        if (_snapshots[snapshotId].exists) {
            revert SnapshotAlreadyExists(snapshotId);
        }

        uint64 createdAt = _toUint64(block.timestamp);

        _snapshots[snapshotId] = SnapshotMetadata({
            createdAt: createdAt,
            blockNumber: block.number,
            poolCount: uint32(poolCount),
            configurationSnapshotId: configurationSnapshotId,
            exists: true
        });

        for (uint256 i; i < poolCount; ++i) {
            address pool = _configurationPools[configurationSnapshotId][i];

            _snapshotPool(snapshotId, configurationSnapshotId, pool);
        }

        emit SnapshotCreated(snapshotId, createdAt, block.number, uint32(poolCount));
    }

    function createSnapshot() external override onlySnapshotCreator returns (bytes32 snapshotId) {
        bytes32 configurationSnapshotId = _createConfigurationSnapshot();

        return _createSnapshot(configurationSnapshotId);
    }

    function createSnapshot(bytes32 configurationSnapshotId) external override returns (bytes32 snapshotId) {
        return _createSnapshot(configurationSnapshotId);
    }

    function _snapshotPool(bytes32 snapshotId, bytes32 configurationSnapshotId, address pool) internal {
        if (pool == address(0) || pool.code.length == 0) {
            revert InvalidPool(pool);
        }

        PoolConfigurationSnapshot storage poolConfiguration = _configurationPoolSnapshots[configurationSnapshotId][pool];

        if (!poolConfiguration.exists) {
            revert PoolNotInSnapshot(pool);
        }

        address token0 = poolConfiguration.token0;
        address token1 = poolConfiguration.token1;

        // Ensure that the pool identity has not changed since configuration capture.
        if (ILPPoolReserves(pool).token0() != token0 || ILPPoolReserves(pool).token1() != token1) {
            revert InvalidPool(pool);
        }

        AssetConfig memory config0 = _configurationAssetSnapshots[configurationSnapshotId][token0];

        AssetConfig memory config1 = _configurationAssetSnapshots[configurationSnapshotId][token1];

        if (!config0.enabled) {
            revert AssetNotConfigured(token0);
        }

        if (!config1.enabled) {
            revert AssetNotConfigured(token1);
        }

        _snapshotAsset(snapshotId, token0, config0);
        _snapshotAsset(snapshotId, token1, config1);

        (uint112 reserve0, uint112 reserve1,) = ILPPoolReserves(pool).getReserves();

        uint256 totalSupply = IERC20(pool).totalSupply();

        _poolSnapshots[snapshotId][pool] = PoolSnapshot({
            token0: token0,
            token1: token1,
            reserve0: reserve0,
            reserve1: reserve1,
            totalSupply: totalSupply,
            token0Decimals: config0.tokenDecimals,
            token1Decimals: config1.tokenDecimals,
            exists: true
        });

        emit PoolSnapshotted(snapshotId, pool, token0, token1, reserve0, reserve1, totalSupply);
    }

    /// @notice Checks whether a pool belongs to a valuation snapshot.
    function poolIncludedInSnapshot(bytes32 snapshotId, address pool) external view override returns (bool) {
        if (!_snapshots[snapshotId].exists) {
            revert SnapshotNotFound(snapshotId);
        }

        return _poolSnapshots[snapshotId][pool].exists;
    }

    // ---------------------------------------------------------------------
    // LP valuation
    // ---------------------------------------------------------------------

    /// @notice Returns the USD value of an LP position at a fixed snapshot.
    function getLPValue(bytes32 snapshotId, address pool, uint256 lpAmount)
        external
        view
        override
        returns (uint256 valueUsd)
    {
        if (!_snapshots[snapshotId].exists) {
            revert SnapshotNotFound(snapshotId);
        }

        PoolSnapshot storage poolData = _poolSnapshots[snapshotId][pool];

        if (!poolData.exists) {
            revert PoolNotInSnapshot(pool);
        }

        if (lpAmount == 0) return 0;

        if (poolData.totalSupply == 0 || poolData.reserve0 == 0 || poolData.reserve1 == 0) {
            return 0;
        }

        if (lpAmount > poolData.totalSupply) {
            revert LPAmountExceedsSupply(lpAmount, poolData.totalSupply);
        }

        PriceSnapshot storage price0 = _priceSnapshots[snapshotId][poolData.token0];

        PriceSnapshot storage price1 = _priceSnapshots[snapshotId][poolData.token1];

        uint256 reserveValue0 =
            Math.mulDiv(uint256(poolData.reserve0), price0.priceUsd, 10 ** uint256(poolData.token0Decimals));

        uint256 reserveValue1 =
            Math.mulDiv(uint256(poolData.reserve1), price1.priceUsd, 10 ** uint256(poolData.token1Decimals));

        uint256 totalPoolValue = reserveValue0 + reserveValue1;

        valueUsd = Math.mulDiv(totalPoolValue, lpAmount, poolData.totalSupply);
    }

    // ---------------------------------------------------------------------
    // Snapshot views
    // ---------------------------------------------------------------------

    function snapshotExists(bytes32 snapshotId) external view override returns (bool) {
        return _snapshots[snapshotId].exists;
    }

    function snapshotTimestamp(bytes32 snapshotId) external view override returns (uint64) {
        if (!_snapshots[snapshotId].exists) {
            revert SnapshotNotFound(snapshotId);
        }

        return _snapshots[snapshotId].createdAt;
    }

    function getSnapshotMetadata(bytes32 snapshotId) external view returns (SnapshotMetadata memory) {
        if (!_snapshots[snapshotId].exists) {
            revert SnapshotNotFound(snapshotId);
        }

        return _snapshots[snapshotId];
    }

    function getPoolSnapshot(bytes32 snapshotId, address pool) external view returns (PoolSnapshot memory) {
        if (!_snapshots[snapshotId].exists) {
            revert SnapshotNotFound(snapshotId);
        }

        if (!_poolSnapshots[snapshotId][pool].exists) {
            revert PoolNotInSnapshot(pool);
        }

        return _poolSnapshots[snapshotId][pool];
    }

    function getPriceSnapshot(bytes32 snapshotId, address token) external view returns (PriceSnapshot memory) {
        if (!_snapshots[snapshotId].exists) {
            revert SnapshotNotFound(snapshotId);
        }

        if (!_priceSnapshots[snapshotId][token].exists) {
            revert AssetNotConfigured(token);
        }

        return _priceSnapshots[snapshotId][token];
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _toUint64(uint256 value) internal pure returns (uint64) {
        if (value > type(uint64).max) revert TimestampOverflow();
        return uint64(value);
    }
}
