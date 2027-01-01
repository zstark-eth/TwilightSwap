// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";

import {LPNFT} from "../../../src/adapters/lp/LPNFT.sol";
import {LPPortfolioTypes} from "../../../src/adapters/lp/LPPortfolioTypes.sol";
import {MockLPFactory, MockLPToken} from "../../mocks/MockLPFactory.sol";

contract LPNFTTest is Test {
    LPNFT internal portfolio;
    MockLPFactory internal factory;
    MockLPToken internal poolA;
    MockLPToken internal poolB;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        vm.warp(1_000);

        factory = new MockLPFactory();

        poolA = new MockLPToken(address(0x1001), address(0x1002));
        poolB = new MockLPToken(address(0x2001), address(0x2002));

        factory.registerPool(address(poolA));
        factory.registerPool(address(poolB));

        portfolio = new LPNFT(address(factory));

        portfolio.setPoolWhitelisted(address(poolA), true);
        portfolio.setPoolWhitelisted(address(poolB), true);

        poolA.mint(address(this), 10_000 ether);
        poolB.mint(address(this), 10_000 ether);

        poolA.approve(address(portfolio), type(uint256).max);
        poolB.approve(address(portfolio), type(uint256).max);
    }

    function _createPortfolioForAlice() internal returns (uint256 tokenId) {
        poolA.mint(alice, 100 ether);

        vm.startPrank(alice);
        poolA.approve(address(portfolio), type(uint256).max);
        tokenId = portfolio.depositLP(address(poolA), 100 ether);
        vm.stopPrank();
    }

    function _createPortfolioForBob() internal returns (uint256 tokenId) {
        poolA.mint(bob, 100 ether);

        vm.startPrank(bob);
        poolA.approve(address(portfolio), type(uint256).max);
        tokenId = portfolio.depositLP(address(poolA), 100 ether);
        vm.stopPrank();
    }

    function testDepositCreatesPortfolio() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        assertEq(portfolio.ownerOf(tokenId), address(this));
        assertEq(portfolio.portfolioOf(address(this)), tokenId);
        assertEq(portfolio.positionCount(tokenId), 1);
        assertEq(poolA.balanceOf(address(portfolio)), 100 ether);

        LPPortfolioTypes.Position memory position = portfolio.positionAt(tokenId, 0);

        assertEq(position.pool, address(poolA));
        assertEq(position.lpAmount, 100 ether);
        assertEq(position.weightedDepositTimestamp, uint64(block.timestamp));
    }

    function testOneAddressCannotOwnTwoPortfolios() public {
        uint256 firstId = portfolio.depositLP(address(poolA), 100 ether);

        uint256 secondId = portfolio.depositLP(address(poolB), 100 ether);

        assertEq(firstId, secondId);
        assertEq(portfolio.positionCount(firstId), 2);
    }

    function testPositionsFromDifferentPoolsHaveIndependentAges() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        uint64 firstDepositTime = portfolio.positionAt(tokenId, 0).weightedDepositTimestamp;

        vm.warp(block.timestamp + 10 days);

        portfolio.depositLP(address(poolB), 100 ether);

        LPPortfolioTypes.Position memory firstPosition = portfolio.positionAt(tokenId, 0);

        LPPortfolioTypes.Position memory secondPosition = portfolio.positionAt(tokenId, 1);

        assertEq(firstPosition.weightedDepositTimestamp, firstDepositTime);

        assertEq(secondPosition.weightedDepositTimestamp, uint64(block.timestamp));
    }

    function testAddingLiquidityRecalculatesOnlyItsPositionAge() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        uint64 firstDepositTime = portfolio.positionAt(tokenId, 0).weightedDepositTimestamp;

        vm.warp(block.timestamp + 10 days);

        uint64 secondDepositTime = uint64(block.timestamp);

        portfolio.depositLP(address(poolB), 100 ether);

        portfolio.depositLP(address(poolA), 100 ether);

        LPPortfolioTypes.Position memory positionA = portfolio.positionAt(tokenId, 0);

        LPPortfolioTypes.Position memory positionB = portfolio.positionAt(tokenId, 1);

        uint64 expectedWeightedTimestamp = uint64(
            uint256(firstDepositTime) + (uint256(secondDepositTime - firstDepositTime) * 100 ether) / (200 ether)
        );

        assertEq(positionA.weightedDepositTimestamp, expectedWeightedTimestamp);

        assertEq(positionB.weightedDepositTimestamp, secondDepositTime);

        assertEq(positionA.lpAmount, 200 ether);
    }

    function testTransferResetsPortfolioAge() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        uint64 oldTransferTime = portfolio.lastTransferAt(tokenId);

        vm.warp(block.timestamp + 5 days);

        uint64 transferTime = uint64(block.timestamp);

        portfolio.transferFrom(address(this), alice, tokenId);

        assertEq(portfolio.ownerOf(tokenId), alice);
        assertEq(portfolio.portfolioOf(address(this)), 0);
        assertEq(portfolio.portfolioOf(alice), tokenId);
        assertGt(transferTime, oldTransferTime);
        assertEq(portfolio.lastTransferAt(tokenId), transferTime);

        // The original deposit timestamp remains unchanged.
        LPPortfolioTypes.Position memory position = portfolio.positionAt(tokenId, 0);

        assertEq(position.weightedDepositTimestamp, oldTransferTime);
    }

    function testCannotTransferToAddressWithExistingPortfolio() public {
        uint256 senderTokenId = portfolio.depositLP(address(poolA), 100 ether);

        _createPortfolioForAlice();

        vm.expectPartialRevert(LPNFT.RecipientAlreadyHasPortfolio.selector);

        portfolio.transferFrom(address(this), alice, senderTokenId);
    }

    function testDelistedPoolCanStillBeWithdrawn() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.setPoolWhitelisted(address(poolA), false);

        portfolio.withdrawLP(tokenId, address(poolA), 100 ether);

        assertEq(poolA.balanceOf(address(this)), 10_000 ether);

        vm.expectPartialRevert(LPNFT.PoolNotWhitelisted.selector);

        portfolio.depositLP(address(poolA), 1 ether);
    }

    function testEmptyPortfolioCanBeBurned() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.withdrawLP(tokenId, address(poolA), 100 ether);

        assertEq(portfolio.positionCount(tokenId), 0);
        assertEq(portfolio.portfolioOf(address(this)), tokenId);

        portfolio.burnEmptyPortfolio(tokenId);

        assertEq(portfolio.portfolioOf(address(this)), 0);

        vm.expectRevert();

        portfolio.ownerOf(tokenId);
    }

    function testCannotBurnNonEmptyPortfolio() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        vm.expectPartialRevert(LPNFT.PortfolioNotEmpty.selector);

        portfolio.burnEmptyPortfolio(tokenId);
    }

    function testLockCannotBeShortened() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.setAdapter(address(this));

        uint64 firstLock = uint64(block.timestamp + 10 days);
        uint64 shorterLock = uint64(block.timestamp + 5 days);

        portfolio.lockParticipation(bytes32(tokenId), firstLock);

        portfolio.lockParticipation(bytes32(tokenId), shorterLock);

        assertEq(portfolio.participationLockedUntil(bytes32(tokenId)), firstLock);

        vm.expectPartialRevert(LPNFT.PortfolioLocked.selector);

        portfolio.withdrawLP(tokenId, address(poolA), 1 ether);

        vm.expectPartialRevert(LPNFT.PortfolioLocked.selector);

        portfolio.transferFrom(address(this), alice, tokenId);

        vm.warp(firstLock);

        portfolio.withdrawLP(tokenId, address(poolA), 1 ether);
    }

    function testOnlyConfiguredAdapterCanLock() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        vm.expectPartialRevert(LPNFT.UnauthorizedAdapter.selector);

        portfolio.lockParticipation(bytes32(tokenId), uint64(block.timestamp + 1 days));
    }

    function testTransferAssetsToExistingPortfolio() public {
        uint256 senderTokenId = portfolio.depositLP(address(poolA), 100 ether);

        uint256 recipientTokenId = _createPortfolioForAlice();

        uint64 recipientTransferTime = portfolio.lastTransferAt(recipientTokenId);

        vm.warp(block.timestamp + 1 days);

        portfolio.transferAssetsToPortfolioOwner(senderTokenId, alice);

        assertEq(poolA.balanceOf(alice), 100 ether);

        assertEq(portfolio.portfolioOf(address(this)), 0);
        assertEq(portfolio.portfolioOf(alice), recipientTokenId);

        assertEq(portfolio.ownerOf(recipientTokenId), alice);

        // The recipient's NFT and age must remain unchanged.
        assertEq(portfolio.lastTransferAt(recipientTokenId), recipientTransferTime);

        vm.expectRevert();
        portfolio.ownerOf(senderTokenId);
    }

    function testCannotRegisterAnUnrecognizedPool() public {
        MockLPToken fakePool = new MockLPToken(address(0x3001), address(0x3002));

        fakePool.mint(address(this), 100 ether);
        fakePool.approve(address(portfolio), type(uint256).max);

        vm.expectPartialRevert(LPNFT.InvalidPool.selector);

        portfolio.depositLP(address(fakePool), 100 ether);
    }

    function testWeightedDepositTimestampRoundsUp() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 1 ether);

        uint64 firstTimestamp = portfolio.positionAt(tokenId, 0).weightedDepositTimestamp;

        vm.warp(block.timestamp + 10);

        portfolio.depositLP(address(poolA), 2 ether);

        LPPortfolioTypes.Position memory position = portfolio.positionAt(tokenId, 0);

        // 10 seconds * 2 / 3 = 6.666...
        // The timestamp must round up to 7 seconds.
        assertEq(position.weightedDepositTimestamp, firstTimestamp + 7);
    }

    function testOnlyAdapterCanLockConfiguration() public {
        vm.expectPartialRevert(LPNFT.UnauthorizedAdapter.selector);

        portfolio.lockConfigurationUntil(uint64(block.timestamp + 1 days));
    }

    function testConfigurationLockBlocksWhitelistChangesUntilDeadline() public {
        portfolio.setAdapter(address(this));

        uint64 deadline = uint64(block.timestamp + 1 days);

        portfolio.lockConfigurationUntil(deadline);

        assertEq(portfolio.configurationLockedUntil(), deadline);

        vm.expectPartialRevert(LPNFT.ConfigurationLocked.selector);

        portfolio.setPoolWhitelisted(address(poolA), false);

        // Configuration unlocks automatically at the exact deadline.
        vm.warp(deadline);

        portfolio.setPoolWhitelisted(address(poolA), false);

        assertFalse(portfolio.isPoolWhitelisted(address(poolA)));
    }

    function testConfigurationLockCannotBeShortened() public {
        portfolio.setAdapter(address(this));

        uint64 firstDeadline = uint64(block.timestamp + 10 days);
        uint64 shorterDeadline = uint64(block.timestamp + 5 days);

        portfolio.lockConfigurationUntil(firstDeadline);
        portfolio.lockConfigurationUntil(shorterDeadline);

        assertEq(portfolio.configurationLockedUntil(), firstDeadline);
    }

    function testSnapshotLockBlocksPortfolioMutationsUntilReleased() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.setAdapter(address(this));

        bytes32 snapshotLockId = keccak256("proposal-1-participant");

        portfolio.lockParticipationForSnapshot(bytes32(tokenId), snapshotLockId);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);

        vm.expectPartialRevert(LPNFT.PortfolioSnapshotLocked.selector);
        portfolio.withdrawLP(tokenId, address(poolA), 1 ether);

        vm.expectPartialRevert(LPNFT.PortfolioSnapshotLocked.selector);
        portfolio.transferFrom(address(this), alice, tokenId);

        portfolio.releaseParticipationSnapshotLock(bytes32(tokenId), snapshotLockId);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 0);

        portfolio.withdrawLP(tokenId, address(poolA), 1 ether);
    }

    function testMultipleSnapshotLocksAreIndependent() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.setAdapter(address(this));

        bytes32 firstLock = keccak256("proposal-1");
        bytes32 secondLock = keccak256("proposal-2");

        portfolio.lockParticipationForSnapshot(bytes32(tokenId), firstLock);
        portfolio.lockParticipationForSnapshot(bytes32(tokenId), secondLock);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 2);

        portfolio.releaseParticipationSnapshotLock(bytes32(tokenId), firstLock);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);

        vm.expectPartialRevert(LPNFT.PortfolioSnapshotLocked.selector);
        portfolio.withdrawLP(tokenId, address(poolA), 1 ether);

        portfolio.releaseParticipationSnapshotLock(bytes32(tokenId), secondLock);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 0);

        portfolio.withdrawLP(tokenId, address(poolA), 1 ether);
    }

    function testSnapshotLockCannotBeDuplicatedOrReleasedTwice() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.setAdapter(address(this));

        bytes32 snapshotLockId = keccak256("proposal-1-participant");

        portfolio.lockParticipationForSnapshot(bytes32(tokenId), snapshotLockId);

        vm.expectPartialRevert(LPNFT.SnapshotLockAlreadyActive.selector);
        portfolio.lockParticipationForSnapshot(bytes32(tokenId), snapshotLockId);

        portfolio.releaseParticipationSnapshotLock(bytes32(tokenId), snapshotLockId);

        vm.expectPartialRevert(LPNFT.SnapshotLockNotActive.selector);
        portfolio.releaseParticipationSnapshotLock(bytes32(tokenId), snapshotLockId);
    }

    function testOnlyAdapterCanCreateOrReleaseSnapshotLocks() public {
        uint256 tokenId = portfolio.depositLP(address(poolA), 100 ether);

        portfolio.setAdapter(address(this));

        bytes32 snapshotLockId = keccak256("proposal-1-participant");

        vm.expectPartialRevert(LPNFT.UnauthorizedAdapter.selector);
        vm.prank(alice);
        portfolio.lockParticipationForSnapshot(bytes32(tokenId), snapshotLockId);

        portfolio.lockParticipationForSnapshot(bytes32(tokenId), snapshotLockId);

        vm.expectPartialRevert(LPNFT.UnauthorizedAdapter.selector);
        vm.prank(alice);
        portfolio.releaseParticipationSnapshotLock(bytes32(tokenId), snapshotLockId);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);
    }
}
