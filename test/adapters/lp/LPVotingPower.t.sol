// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";

import {LPNFT} from "../../../src/adapters/lp/LPNFT.sol";
import {LPValuator} from "../../../src/adapters/lp/LPValuator.sol";
import {LPVotingPower} from "../../../src/adapters/lp/LPVotingPower.sol";

import {MockLPFactory, MockLPToken} from "../../mocks/MockLPFactory.sol";
import {MockAsset} from "../../mocks/MockAsset.sol";
import {MockV3Aggregator} from "../../mocks/MockV3Aggregator.sol";

contract LPVotingPowerTest is Test {
    uint64 internal constant MIN_AGE = 50 days;

    MockLPFactory internal factory;
    LPNFT internal portfolio;
    LPValuator internal valuator;
    LPVotingPower internal votingPower;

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

        pool.setReserves(uint112(10 ether), uint112(20_000 * 1e6));

        pool.mint(address(this), 1_000 ether);
        pool.approve(address(portfolio), type(uint256).max);

        ethUsdFeed = new MockV3Aggregator(8, 200_000_000_000);

        usdcUsdFeed = new MockV3Aggregator(8, 100_000_000);

        valuator = new LPValuator(address(portfolio));

        valuator.setAssetConfig(address(weth), address(ethUsdFeed), 1 days);

        valuator.setAssetConfig(address(usdc), address(usdcUsdFeed), 1 days);

        // The test contract acts as Governance Core.
        votingPower = new LPVotingPower(address(portfolio), address(valuator), address(this));

        portfolio.setAdapter(address(votingPower));
        valuator.setSnapshotCreator(address(votingPower));
    }

    function _createSnapshot() internal returns (bytes32 snapshotId) {
        (snapshotId,) = votingPower.createValuationSnapshot();
    }

    function _deposit() internal returns (uint256 tokenId) {
        tokenId = portfolio.depositLP(address(pool), 10 ether);
    }

    function _refreshFeeds() internal {
        ethUsdFeed.setAnswer(200_000_000_000);
        usdcUsdFeed.setAnswer(100_000_000);
    }

    function _lock(uint256 tokenId, uint64 duration) internal {
        votingPower.lockParticipation(bytes32(tokenId), uint64(block.timestamp) + duration);
    }

    function _maturePortfolioAndSnapshot() internal returns (uint256 tokenId, bytes32 snapshotId) {
        tokenId = _deposit();

        vm.warp(block.timestamp + MIN_AGE);

        _refreshFeeds();
        _lock(tokenId, 7 days);

        snapshotId = _createSnapshot();
    }

    // ---------------------------------------------------------------------
    // Eligibility
    // ---------------------------------------------------------------------

    function testMaturePositionReturnsEligibleValue() public {
        (uint256 tokenId, bytes32 snapshotId) = _maturePortfolioAndSnapshot();

        uint256 value =
            _getEligibleValue(bytes32(tokenId), address(this), valuator.snapshotTimestamp(snapshotId), snapshotId);

        // 10 LP out of 1,000 LP.
        // Total pool value is $40,000.
        // Expected eligible value is $400.
        assertEq(value, 400 ether);
    }

    function testImmaturePositionReturnsZero() public {
        uint256 tokenId = _deposit();

        vm.warp(block.timestamp + 49 days);

        _refreshFeeds();
        _lock(tokenId, 7 days);

        bytes32 snapshotId = _createSnapshot();

        uint256 value =
            _getEligibleValue(bytes32(tokenId), address(this), valuator.snapshotTimestamp(snapshotId), snapshotId);

        assertEq(value, 0);
    }

    function testPositionMaturesAtExactAgeBoundary() public {
        (uint256 tokenId, bytes32 snapshotId) = _maturePortfolioAndSnapshot();

        uint256 value =
            _getEligibleValue(bytes32(tokenId), address(this), valuator.snapshotTimestamp(snapshotId), snapshotId);

        assertGt(value, 0);
    }

    // ---------------------------------------------------------------------
    // Ownership and transfers
    // ---------------------------------------------------------------------

    function testOnlyCurrentOwnerCanReadEligibleValue() public {
        (uint256 tokenId, bytes32 snapshotId) = _maturePortfolioAndSnapshot();

        // Read the timestamp before setting the revert expectation.
        uint64 snapshotTime = valuator.snapshotTimestamp(snapshotId);

        vm.expectPartialRevert(LPVotingPower.NotPortfolioOwner.selector);

        _getEligibleValue(bytes32(tokenId), alice, snapshotTime, snapshotId);
    }

    function testTransferResetsPositionMaturity() public {
        uint256 tokenId = _deposit();

        vm.warp(block.timestamp + MIN_AGE);

        portfolio.transferFrom(address(this), alice, tokenId);

        _refreshFeeds();
        _lock(tokenId, 7 days);

        bytes32 snapshotId = _createSnapshot();

        uint256 value = _getEligibleValue(bytes32(tokenId), alice, valuator.snapshotTimestamp(snapshotId), snapshotId);

        assertEq(value, 0);
    }

    // ---------------------------------------------------------------------
    // Snapshot rules
    // ---------------------------------------------------------------------

    function testEligibilityUsesSnapshotWhitelist() public {
        (uint256 tokenId, bytes32 snapshotId) = _maturePortfolioAndSnapshot();

        // Delisting after snapshot does not change this DAO's snapshot.
        portfolio.setPoolWhitelisted(address(pool), false);

        uint256 value =
            _getEligibleValue(bytes32(tokenId), address(this), valuator.snapshotTimestamp(snapshotId), snapshotId);

        assertEq(value, 400 ether);
    }

    function testRejectsWrongSnapshotTimestamp() public {
        (uint256 tokenId, bytes32 snapshotId) = _maturePortfolioAndSnapshot();

        uint64 correctTimestamp = valuator.snapshotTimestamp(snapshotId);

        vm.expectPartialRevert(LPVotingPower.SnapshotTimestampMismatch.selector);

        _getEligibleValue(bytes32(tokenId), address(this), correctTimestamp + 1, snapshotId);
    }

    function testRejectsUnknownSnapshot() public {
        uint256 tokenId = _deposit();

        vm.expectPartialRevert(LPVotingPower.InvalidSnapshot.selector);

        _getEligibleValue(bytes32(tokenId), address(this), uint64(block.timestamp), bytes32(uint256(123)));
    }

    // ---------------------------------------------------------------------
    // Locks
    // ---------------------------------------------------------------------

    function testExpiredLockPreventsValuation() public {
        uint256 tokenId = _deposit();

        vm.warp(block.timestamp + MIN_AGE);

        _refreshFeeds();
        _lock(tokenId, 1 days);

        bytes32 snapshotId = _createSnapshot();

        // Read the timestamp before setting the revert expectation.
        uint64 snapshotTime = valuator.snapshotTimestamp(snapshotId);

        vm.warp(block.timestamp + 2 days);

        vm.expectPartialRevert(LPVotingPower.ParticipationNotLocked.selector);

        _getEligibleValue(bytes32(tokenId), address(this), snapshotTime, snapshotId);
    }

    function testOnlyGovernanceCanLockParticipation() public {
        uint256 tokenId = _deposit();

        vm.prank(alice);

        vm.expectPartialRevert(LPVotingPower.UnauthorizedGovernance.selector);

        votingPower.lockParticipation(bytes32(tokenId), uint64(block.timestamp + 1 days));
    }

    function testLockIsForwardedToPortfolio() public {
        uint256 tokenId = _deposit();

        uint64 lockedUntil = uint64(block.timestamp + 10 days);

        votingPower.lockParticipation(bytes32(tokenId), lockedUntil);

        assertEq(portfolio.participationLockedUntil(bytes32(tokenId)), lockedUntil);
    }

    // ---------------------------------------------------------------------
    // Adapter source
    // ---------------------------------------------------------------------

    function testAdapterReturnsCorrectSource() public {
        assertEq(address(votingPower.source()), address(portfolio));
    }

    function testParticipationIdOf() public {
        assertEq(votingPower.participationIdOf(address(this)), bytes32(0));

        uint256 tokenId = _deposit();

        assertEq(votingPower.participationIdOf(address(this)), bytes32(tokenId));
    }

    function testGovernanceCanCreateSnapshotThroughAdapter() public {
        (bytes32 snapshotId, uint64 timestamp) = votingPower.createValuationSnapshot();

        assertTrue(valuator.snapshotExists(snapshotId));
        assertEq(timestamp, uint64(block.timestamp));

        // The adapter can create snapshots without owning the valuator.
        assertEq(valuator.owner(), address(this));
        assertEq(valuator.snapshotCreator(), address(votingPower));
    }

    function testOnlyGovernanceCanCreateSnapshotThroughAdapter() public {
        vm.prank(alice);

        vm.expectPartialRevert(LPVotingPower.UnauthorizedGovernance.selector);

        votingPower.createValuationSnapshot();
    }

    function testGovernanceCoreCanBeConfiguredOnce() public {
        LPVotingPower unconfiguredAdapter = new LPVotingPower(address(portfolio), address(valuator), address(0));
        unconfiguredAdapter.setGovernanceCore(address(this));

        assertEq(unconfiguredAdapter.governanceCore(), address(this));

        vm.expectPartialRevert(LPVotingPower.GovernanceCoreAlreadySet.selector);

        unconfiguredAdapter.setGovernanceCore(address(this));
    }

    function _getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 snapshotId
    ) internal view returns (uint256) {
        return votingPower.getEligibleValue(participationId, participant, valuationTimestamp, snapshotId, MIN_AGE);
    }

    function testGovernanceCanLockConfigurationInBothModules() public {
        uint64 deadline = uint64(block.timestamp + 1 days);

        votingPower.lockConfigurationUntil(deadline);

        assertEq(portfolio.configurationLockedUntil(), deadline);
        assertEq(valuator.configurationLockedUntil(), deadline);
    }

    function testOnlyGovernanceCanLockConfiguration() public {
        uint64 deadline = uint64(block.timestamp + 1 days);

        vm.expectPartialRevert(LPVotingPower.UnauthorizedGovernance.selector);

        vm.prank(alice);

        votingPower.lockConfigurationUntil(deadline);
    }

    function testConfigurationLockExtensionUsesLongestDeadline() public {
        uint64 firstDeadline = uint64(block.timestamp + 5 days);
        uint64 extendedDeadline = uint64(block.timestamp + 10 days);
        uint64 shorterDeadline = uint64(block.timestamp + 2 days);

        votingPower.lockConfigurationUntil(firstDeadline);

        votingPower.lockConfigurationUntil(extendedDeadline);

        votingPower.lockConfigurationUntil(shorterDeadline);

        assertEq(portfolio.configurationLockedUntil(), extendedDeadline);
        assertEq(valuator.configurationLockedUntil(), extendedDeadline);
    }
}
