// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";

import {LPNFT} from "../../../src/adapters/lp/LPNFT.sol";
import {LPValuator} from "../../../src/adapters/lp/LPValuator.sol";

import {MockLPFactory, MockLPToken} from "../../mocks/MockLPFactory.sol";
import {MockAsset} from "../../mocks/MockAsset.sol";
import {MockV3Aggregator} from "../../mocks/MockV3Aggregator.sol";

contract LPValuatorTest is Test {
    MockLPFactory internal factory;
    LPNFT internal portfolio;
    LPValuator internal valuator;

    MockAsset internal weth;
    MockAsset internal usdc;

    MockLPToken internal pool;

    MockV3Aggregator internal ethUsdFeed;
    MockV3Aggregator internal usdcUsdFeed;

    address internal alice = makeAddr("alice");

    function setUp() public {
        vm.warp(1_700_000_000);

        weth = new MockAsset("Wrapped Ether", "WETH", 18);
        usdc = new MockAsset("USD Coin", "USDC", 6);

        factory = new MockLPFactory();

        pool = new MockLPToken(address(weth), address(usdc));

        factory.registerPool(address(pool));

        portfolio = new LPNFT(address(factory));

        portfolio.setPoolWhitelisted(address(pool), true);

        // 10 WETH and 20,000 USDC.
        pool.setReserves(uint112(10 ether), uint112(20_000 * 1e6));

        pool.mint(address(this), 1_000 ether);

        // Both feeds use 8 decimals.
        ethUsdFeed = new MockV3Aggregator(8, 200_000_000_000);

        usdcUsdFeed = new MockV3Aggregator(8, 100_000_000);

        valuator = new LPValuator(address(portfolio));

        valuator.setSnapshotCreator(address(this));

        valuator.setAssetConfig(address(weth), address(ethUsdFeed), 1 days);

        valuator.setAssetConfig(address(usdc), address(usdcUsdFeed), 1 days);
    }

    function _createSnapshot() internal returns (bytes32) {
        return valuator.createSnapshot();
    }

    function testSnapshotValuesLPShareWithMixedDecimals() public {
        bytes32 snapshotId = _createSnapshot();

        // 10 WETH * $2,000 = $20,000.
        // 20,000 USDC * $1 = $20,000.
        // Total pool value = $40,000.
        //
        // 10 LP / 1,000 LP = 1%.
        // Expected position value = $400.

        uint256 value = valuator.getLPValue(snapshotId, address(pool), 10 ether);

        assertEq(value, 400 ether);
        assertEq(valuator.snapshotTimestamp(snapshotId), uint64(block.timestamp));
    }

    function testSnapshotIncludesEveryWhitelistedPool() public {
        MockAsset other = new MockAsset("Other", "OTHER", 18);

        MockV3Aggregator otherUsdFeed = new MockV3Aggregator(8, 100_000_000);

        valuator.setAssetConfig(address(other), address(otherUsdFeed), 1 days);

        MockLPToken secondPool = new MockLPToken(address(weth), address(other));

        factory.registerPool(address(secondPool));
        portfolio.setPoolWhitelisted(address(secondPool), true);

        secondPool.setReserves(uint112(5 ether), uint112(10_000 ether));

        secondPool.mint(address(this), 500 ether);

        bytes32 snapshotId = _createSnapshot();

        assertEq(portfolio.whitelistedPoolCount(), 2);

        LPValuator.PoolSnapshot memory secondPoolSnapshot = valuator.getPoolSnapshot(snapshotId, address(secondPool));

        assertTrue(secondPoolSnapshot.exists);
        assertEq(secondPoolSnapshot.totalSupply, 500 ether);
        assertEq(secondPoolSnapshot.reserve0, 5 ether);
        assertEq(secondPoolSnapshot.reserve1, 10_000 ether);
    }

    function testSnapshotPricesAndReservesAreImmutable() public {
        bytes32 oldSnapshot = _createSnapshot();

        uint256 oldValue = valuator.getLPValue(oldSnapshot, address(pool), 10 ether);

        assertEq(oldValue, 400 ether);

        pool.setReserves(uint112(20 ether), uint112(20_000 * 1e6));

        ethUsdFeed.setAnswer(300_000_000_000);

        bytes32 newSnapshot = _createSnapshot();

        uint256 oldSnapshotValue = valuator.getLPValue(oldSnapshot, address(pool), 10 ether);

        uint256 newSnapshotValue = valuator.getLPValue(newSnapshot, address(pool), 10 ether);

        assertEq(oldSnapshotValue, 400 ether);
        assertEq(newSnapshotValue, 800 ether);
    }

    function testRejectsStalePriceFeed() public {
        uint256 staleTimestamp = block.timestamp - 2 days;

        ethUsdFeed.setRoundData(3, 200_000_000_000, staleTimestamp, staleTimestamp, 3);

        vm.expectPartialRevert(LPValuator.StalePriceFeed.selector);

        _createSnapshot();
    }

    function testRejectsFuturePriceTimestamp() public {
        ethUsdFeed.setUpdatedAt(block.timestamp + 1);

        vm.expectPartialRevert(LPValuator.InvalidFeedTimestamp.selector);

        _createSnapshot();
    }

    function testRejectsZeroPrice() public {
        ethUsdFeed.setAnswer(0);

        vm.expectPartialRevert(LPValuator.InvalidFeedPrice.selector);

        _createSnapshot();
    }

    function testRejectsNegativePrice() public {
        ethUsdFeed.setAnswer(-1);

        vm.expectPartialRevert(LPValuator.InvalidFeedPrice.selector);

        _createSnapshot();
    }

    function testRejectsUnconfiguredAsset() public {
        MockAsset other = new MockAsset("Other", "OTHER", 18);

        MockLPToken otherPool = new MockLPToken(address(weth), address(other));

        factory.registerPool(address(otherPool));
        portfolio.setPoolWhitelisted(address(otherPool), true);

        otherPool.setReserves(uint112(1 ether), uint112(1 ether));

        otherPool.mint(address(this), 100 ether);

        vm.expectPartialRevert(LPValuator.AssetNotConfigured.selector);

        _createSnapshot();
    }

    function testEmptyWhitelistedPoolHasZeroValue() public {
        MockAsset other = new MockAsset("Other", "OTHER", 18);

        MockV3Aggregator otherUsdFeed = new MockV3Aggregator(8, 100_000_000);

        valuator.setAssetConfig(address(other), address(otherUsdFeed), 1 days);

        MockLPToken emptyPool = new MockLPToken(address(weth), address(other));

        factory.registerPool(address(emptyPool));
        portfolio.setPoolWhitelisted(address(emptyPool), true);

        bytes32 snapshotId = _createSnapshot();

        assertEq(valuator.getLPValue(snapshotId, address(emptyPool), 1 ether), 0);
    }

    function testUnlistedPoolCannotBeValuedInSnapshot() public {
        bytes32 snapshotId = _createSnapshot();

        MockLPToken unlistedPool = new MockLPToken(address(weth), address(usdc));

        vm.expectPartialRevert(LPValuator.PoolNotInSnapshot.selector);

        valuator.getLPValue(snapshotId, address(unlistedPool), 1 ether);
    }

    function testRejectsLPAmountAboveTotalSupply() public {
        bytes32 snapshotId = _createSnapshot();

        vm.expectPartialRevert(LPValuator.LPAmountExceedsSupply.selector);

        valuator.getLPValue(snapshotId, address(pool), 1_001 ether);
    }

    function testRejectsUnauthorizedSnapshotCreation() public {
        vm.expectPartialRevert(LPValuator.UnauthorizedSnapshotCreator.selector);
        vm.prank(alice);

        valuator.createSnapshot();
    }

    function testUnknownSnapshotIsRejected() public {
        vm.expectPartialRevert(LPValuator.SnapshotNotFound.selector);

        valuator.getLPValue(bytes32(uint256(123)), address(pool), 1 ether);
    }

    function testRejectsTokenDecimalsAbove18() public {
        MockAsset unsupported = new MockAsset("Unsupported", "UNSUPPORTED", 24);

        MockV3Aggregator feed = new MockV3Aggregator(8, 100_000_000);

        vm.expectPartialRevert(LPValuator.UnsupportedTokenDecimals.selector);

        valuator.setAssetConfig(address(unsupported), address(feed), 1 days);
    }

    function testDelistedPoolIsNotIncludedInNewSnapshot() public {
        portfolio.setPoolWhitelisted(address(pool), false);

        assertEq(portfolio.whitelistedPoolCount(), 0);

        vm.expectPartialRevert(LPValuator.InvalidSnapshotPoolCount.selector);

        valuator.createSnapshot();
    }

    function testRejectsIncompleteOracleRound() public {
        ethUsdFeed.setRoundData(5, 200_000_000_000, block.timestamp, block.timestamp, 4);

        vm.expectPartialRevert(LPValuator.InvalidFeedRound.selector);

        _createSnapshot();
    }

    function testRejectsInvalidRoundStartTimestamp() public {
        ethUsdFeed.setRoundData(5, 200_000_000_000, 0, block.timestamp, 5);

        vm.expectPartialRevert(LPValuator.InvalidFeedTimestamp.selector);

        _createSnapshot();
    }

    function testOnlyOwnerCanChangeSnapshotCreator() public {
        MockLPFactory replacement = new MockLPFactory();

        vm.expectRevert();
        vm.prank(alice);

        valuator.setSnapshotCreator(address(replacement));
    }

    function testOwnerCanRotateSnapshotCreator() public {
        MockLPFactory replacement = new MockLPFactory();

        valuator.setSnapshotCreator(address(replacement));

        assertEq(valuator.snapshotCreator(), address(replacement));
    }

    function testOwnerCanUpdateAssetConfigAfterSnapshotCreatorIsConfigured() public {
        MockV3Aggregator replacementFeed = new MockV3Aggregator(8, 210_000_000_000);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        (address configuredFeed,,,,) = valuator.assetConfigs(address(weth));

        assertEq(configuredFeed, address(replacementFeed));
        assertEq(valuator.owner(), address(this));
    }

    function testOnlySnapshotCreatorCanLockConfiguration() public {
        vm.expectPartialRevert(LPValuator.UnauthorizedSnapshotCreator.selector);

        vm.prank(alice);

        valuator.lockConfigurationUntil(uint64(block.timestamp + 1 days));
    }

    function testConfigurationLockBlocksAssetConfigUntilDeadline() public {
        uint64 deadline = uint64(block.timestamp + 1 days);

        valuator.lockConfigurationUntil(deadline);

        MockV3Aggregator replacementFeed = new MockV3Aggregator(8, 210_000_000_000);

        vm.expectPartialRevert(LPValuator.ConfigurationLocked.selector);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        vm.warp(deadline);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        (address configuredFeed,,,,) = valuator.assetConfigs(address(weth));

        assertEq(configuredFeed, address(replacementFeed));
    }

    function testConfigurationLockBlocksSnapshotCreatorRotation() public {
        uint64 deadline = uint64(block.timestamp + 1 days);

        valuator.lockConfigurationUntil(deadline);

        MockLPFactory replacement = new MockLPFactory();

        vm.expectPartialRevert(LPValuator.ConfigurationLocked.selector);

        valuator.setSnapshotCreator(address(replacement));
    }

    function testConfigurationLockCannotBeShortened() public {
        uint64 firstDeadline = uint64(block.timestamp + 10 days);
        uint64 shorterDeadline = uint64(block.timestamp + 5 days);

        valuator.lockConfigurationUntil(firstDeadline);
        valuator.lockConfigurationUntil(shorterDeadline);

        assertEq(valuator.configurationLockedUntil(), firstDeadline);
    }

    function testConfigurationSnapshotPinsWhitelistAfterDelisting() public {
        bytes32 configurationSnapshotId = valuator.createConfigurationSnapshot();

        portfolio.setPoolWhitelisted(address(pool), false);

        assertFalse(portfolio.isPoolWhitelisted(address(pool)));

        bytes32 valuationSnapshotId = valuator.createSnapshot(configurationSnapshotId);

        assertTrue(valuator.poolIncludedInSnapshot(valuationSnapshotId, address(pool)));

        assertEq(valuator.getLPValue(valuationSnapshotId, address(pool), 10 ether), 400 ether);
    }

    function testConfigurationSnapshotPinsOracleFeedAddress() public {
        bytes32 configurationSnapshotId = valuator.createConfigurationSnapshot();

        // Change the current WETH feed after the configuration snapshot.
        MockV3Aggregator replacementFeed = new MockV3Aggregator(8, 400_000_000_000);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        // Valuation must still use the original feed address.
        bytes32 valuationSnapshotId = valuator.createSnapshot(configurationSnapshotId);

        assertEq(valuator.getLPValue(valuationSnapshotId, address(pool), 10 ether), 400 ether);
    }

    function testConfigurationSnapshotUsesLatestRoundFromPinnedFeed() public {
        bytes32 configurationSnapshotId = valuator.createConfigurationSnapshot();

        // The original feed receives a new price during registration.
        ethUsdFeed.setAnswer(300_000_000_000);

        // The configured feed address is changed, but the old address remains pinned.
        MockV3Aggregator replacementFeed = new MockV3Aggregator(8, 4_000_000_000);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        bytes32 valuationSnapshotId = valuator.createSnapshot(configurationSnapshotId);

        // 10 WETH * $3,000 + 20,000 USDC = $50,000.
        // 10 LP / 1,000 LP = 1%.
        assertEq(valuator.getLPValue(valuationSnapshotId, address(pool), 10 ether), 500 ether);
    }

    function testUnknownConfigurationSnapshotIsRejected() public {
        bytes32 unknownConfigurationSnapshotId = bytes32(uint256(123));

        vm.expectPartialRevert(LPValuator.ConfigurationSnapshotNotFound.selector);

        valuator.createSnapshot(unknownConfigurationSnapshotId);
    }

    function testConfigurationSnapshotCanBeConsumedAfterSnapshotCreatorRotation() public {
        bytes32 configurationSnapshotId = valuator.createConfigurationSnapshot();

        MockLPFactory replacement = new MockLPFactory();

        // The current creator is rotated after the configuration was captured.
        valuator.setSnapshotCreator(address(replacement));

        // The original creator remains authorized for this specific snapshot.
        bytes32 valuationSnapshotId = valuator.createSnapshot(configurationSnapshotId);

        assertTrue(valuator.snapshotExists(valuationSnapshotId));
    }

    function testConfigurationSnapshotCannotBeConsumedTwice() public {
        bytes32 configurationSnapshotId = valuator.createConfigurationSnapshot();

        bytes32 firstSnapshotId = valuator.createSnapshot(configurationSnapshotId);

        assertTrue(valuator.snapshotExists(firstSnapshotId));

        vm.expectPartialRevert(LPValuator.ConfigurationSnapshotAlreadyConsumed.selector);

        valuator.createSnapshot(configurationSnapshotId);
    }
}
