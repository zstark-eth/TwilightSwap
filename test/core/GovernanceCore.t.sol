// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";

import {LPNFT} from "../../src/adapters/lp/LPNFT.sol";
import {LPValuator} from "../../src/adapters/lp/LPValuator.sol";
import {LPVotingPower} from "../../src/adapters/lp/LPVotingPower.sol";

import {GovernanceCore} from "../../src/core/GovernanceCore.sol";
import {ProposalTypes} from "../../src/core/ProposalTypes.sol";

import {MockLPFactory, MockLPToken} from "../mocks/MockLPFactory.sol";
import {MockAsset} from "../mocks/MockAsset.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

contract GovernanceCoreTest is Test {
    uint64 internal constant MIN_POSITION_AGE = 50 days;

    uint256 internal constant MIN_SUPPORTER_VALUE = 500 ether;

    bytes32 internal constant PROPOSAL_HASH = keccak256("Change protocol parameters");

    string internal constant PROPOSAL_URI = "ipfs://twilight-proposal-001";

    MockLPFactory internal factory;
    LPNFT internal portfolio;
    LPValuator internal valuator;
    LPVotingPower internal votingPower;
    GovernanceCore internal governance;

    MockAsset internal weth;
    MockAsset internal usdc;

    MockLPToken internal pool;

    MockV3Aggregator internal ethUsdFeed;
    MockV3Aggregator internal usdcUsdFeed;

    address internal proposer = makeAddr("proposer");
    address internal weakProposer = makeAddr("weakProposer");
    address internal weakSupporter = makeAddr("weakSupporter");

    address[20] internal supporters;

    function setUp() public {
        vm.warp(1_700_000_000);

        // -------------------------------------------------------------
        // Assets and LP pool
        // -------------------------------------------------------------

        weth = new MockAsset("Wrapped Ether", "WETH", 18);
        usdc = new MockAsset("USD Coin", "USDC", 6);

        factory = new MockLPFactory();

        pool = new MockLPToken(address(weth), address(usdc));

        factory.registerPool(address(pool));

        // Total reserve value: $40,000.
        pool.setReserves(uint112(10 ether), uint112(20_000 * 1e6));

        // Total LP supply: 1,000 LP.
        pool.mint(address(this), 1_000 ether);

        // -------------------------------------------------------------
        // Portfolio
        // -------------------------------------------------------------

        portfolio = new LPNFT(address(factory));

        portfolio.setPoolWhitelisted(address(pool), true);

        // -------------------------------------------------------------
        // Price feeds and valuation
        // -------------------------------------------------------------

        ethUsdFeed = new MockV3Aggregator(8, 200_000_000_000);

        usdcUsdFeed = new MockV3Aggregator(8, 100_000_000);

        valuator = new LPValuator(address(portfolio));

        valuator.setAssetConfig(address(weth), address(ethUsdFeed), 1 days);

        valuator.setAssetConfig(address(usdc), address(usdcUsdFeed), 1 days);

        // -------------------------------------------------------------
        // Adapter and Governance Core
        // -------------------------------------------------------------

        votingPower = new LPVotingPower(address(portfolio), address(valuator), address(0), MIN_POSITION_AGE);

        portfolio.setAdapter(address(votingPower));

        // Only the adapter may create valuation snapshots.
        valuator.transferOwnership(address(votingPower));

        governance = new GovernanceCore(address(votingPower), MIN_SUPPORTER_VALUE);

        votingPower.setGovernanceCore(address(governance));

        // -------------------------------------------------------------
        // Mature LP portfolios
        // -------------------------------------------------------------

        _depositFor(proposer, 250 ether);

        for (uint256 i; i < 20; ++i) {
            supporters[i] = address(uint160(0x1000 + i));
            _depositFor(supporters[i], 12.5 ether);
        }

        // $4,000 portfolio: enough to exist, but below proposer minimum.
        _depositFor(weakProposer, 100 ether);

        // $200 portfolio: below supporter minimum.
        _depositFor(weakSupporter, 5 ether);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    function _depositFor(address account, uint256 amount) internal {
        assertTrue(pool.transfer(account, amount));

        vm.startPrank(account);

        pool.approve(address(portfolio), amount);
        portfolio.depositLP(address(pool), amount);

        vm.stopPrank();
    }

    function _maturePositions() internal {
        vm.warp(block.timestamp + MIN_POSITION_AGE);

        ethUsdFeed.setAnswer(200_000_000_000);
        usdcUsdFeed.setAnswer(100_000_000);
    }

    function _createProposal() internal returns (uint256 proposalId) {
        _maturePositions();

        vm.prank(proposer);

        proposalId = governance.createProposal(PROPOSAL_HASH, PROPOSAL_URI);
    }

    function _supportAll(uint256 proposalId, uint256 count) internal {
        for (uint256 i; i < count; ++i) {
            vm.prank(supporters[i]);
            governance.supportProposal(proposalId);
        }
    }

    // ---------------------------------------------------------------------
    // Proposal creation
    // ---------------------------------------------------------------------

    function testCreatesProposalWithValidProposer() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposalId, 1);
        assertEq(proposal.proposer, proposer);
        assertEq(proposal.contentHash, PROPOSAL_HASH);
        assertEq(proposal.metadataURI, PROPOSAL_URI);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.PreDAO));

        assertEq(proposal.createdAt, uint64(block.timestamp));

        assertEq(proposal.preDaoEndsAt, uint64(block.timestamp + 1 days));

        assertEq(proposal.supporterCount, 0);
        assertTrue(proposal.proposerSnapshotId != bytes32(0));
    }

    function testProposerPortfolioIsLockedDuringPreDAO() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        uint256 tokenId = portfolio.portfolioOf(proposer);

        assertEq(portfolio.participationLockedUntil(bytes32(tokenId)), proposal.preDaoEndsAt);

        vm.expectPartialRevert(LPNFT.PortfolioLocked.selector);

        vm.prank(proposer);

        portfolio.withdrawLP(tokenId, address(pool), 1 ether);
    }

    function testRejectsProposerBelowMinimumValue() public {
        _maturePositions();

        vm.expectPartialRevert(GovernanceCore.InsufficientProposerValue.selector);

        vm.prank(weakProposer);

        governance.createProposal(PROPOSAL_HASH, PROPOSAL_URI);
    }

    function testRejectsAddressWithoutPortfolio() public {
        address stranger = makeAddr("stranger");

        _maturePositions();

        vm.expectPartialRevert(GovernanceCore.NoParticipation.selector);

        vm.prank(stranger);

        governance.createProposal(PROPOSAL_HASH, PROPOSAL_URI);
    }

    function testRejectsEmptyProposalHash() public {
        _maturePositions();

        vm.expectPartialRevert(GovernanceCore.InvalidProposalHash.selector);

        vm.prank(proposer);

        governance.createProposal(bytes32(0), PROPOSAL_URI);
    }

    function testEnforcesThirtyDayProposalCooldown() public {
        _createProposal();

        vm.expectPartialRevert(GovernanceCore.ProposalCooldownActive.selector);

        vm.prank(proposer);

        governance.createProposal(keccak256("Another proposal"), "ipfs://twilight-proposal-002");
    }

    // ---------------------------------------------------------------------
    // Support registration
    // ---------------------------------------------------------------------

    function testSupporterCanRegisterSupport() public {
        uint256 proposalId = _createProposal();

        vm.prank(supporters[0]);

        governance.supportProposal(proposalId);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.supporterCount, 1);

        uint256 tokenId = portfolio.portfolioOf(supporters[0]);

        assertTrue(governance.hasSupported(proposalId, bytes32(tokenId)));
    }

    function testRejectsSecondSupportFromSamePortfolio() public {
        uint256 proposalId = _createProposal();

        vm.prank(supporters[0]);
        governance.supportProposal(proposalId);

        vm.expectPartialRevert(GovernanceCore.AlreadySupported.selector);

        vm.prank(supporters[0]);
        governance.supportProposal(proposalId);
    }

    function testRejectsSupporterBelowMinimumValue() public {
        uint256 proposalId = _createProposal();

        vm.expectPartialRevert(GovernanceCore.InsufficientSupporterValue.selector);

        vm.prank(weakSupporter);

        governance.supportProposal(proposalId);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.supporterCount, 0);
    }

    function testProposerIsNotAutomaticallyCountedAsSupporter() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.supporterCount, 0);
    }

    function testProposerCanExplicitlySupportOwnProposal() public {
        uint256 proposalId = _createProposal();

        vm.prank(proposer);

        governance.supportProposal(proposalId);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.supporterCount, 1);
    }

    function testMinimumSupporterValueIsCapturedPerProposal() public {
        uint256 proposalId = _createProposal();

        governance.setMinimumSupporterValue(1_000 ether);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.minimumSupporterValue, MIN_SUPPORTER_VALUE);

        assertEq(governance.minimumSupporterValue(), 1_000 ether);
    }

    function testOnlyOwnerCanChangeSupporterThreshold() public {
        vm.expectRevert();

        vm.prank(proposer);

        governance.setMinimumSupporterValue(1_000 ether);
    }

    function testRejectsZeroSupporterThreshold() public {
        vm.expectPartialRevert(GovernanceCore.InvalidMinimumSupporterValue.selector);

        governance.setMinimumSupporterValue(0);
    }

    // ---------------------------------------------------------------------
    // PreDAO finalization
    // ---------------------------------------------------------------------

    function testPreDAOPassesWithTwentyDistinctSupporters() public {
        uint256 proposalId = _createProposal();

        _supportAll(proposalId, 20);

        ProposalTypes.Proposal memory activeProposal = governance.getProposal(proposalId);

        assertEq(activeProposal.supporterCount, 20);

        vm.warp(activeProposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        ProposalTypes.Proposal memory finalizedProposal = governance.getProposal(proposalId);

        assertEq(uint256(finalizedProposal.status), uint256(ProposalTypes.Status.PreDAOPassed));

        assertEq(finalizedProposal.mainDaoStartsAt, activeProposal.preDaoEndsAt + 3 days);
    }

    function testPreDAOFailsWithNineteenSupporters() public {
        uint256 proposalId = _createProposal();

        _supportAll(proposalId, 19);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        ProposalTypes.Proposal memory finalizedProposal = governance.getProposal(proposalId);

        assertEq(uint256(finalizedProposal.status), uint256(ProposalTypes.Status.PreDAOFailed));

        assertEq(finalizedProposal.mainDaoStartsAt, 0);
    }

    function testCannotFinalizePreDAOBeforeDeadline() public {
        uint256 proposalId = _createProposal();

        vm.expectPartialRevert(GovernanceCore.PreDAOStillActive.selector);

        governance.finalizePreDAO(proposalId);
    }

    function testCannotSupportAfterPreDAODeadline() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.preDaoEndsAt);

        vm.expectPartialRevert(GovernanceCore.ProposalNotActive.selector);

        vm.prank(supporters[0]);

        governance.supportProposal(proposalId);
    }

    function testCannotFinalizePreDAOTwice() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        vm.expectPartialRevert(GovernanceCore.ProposalNotActive.selector);

        governance.finalizePreDAO(proposalId);
    }
}
