// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LPNFT} from "../../src/adapters/lp/LPNFT.sol";
import {LPValuator} from "../../src/adapters/lp/LPValuator.sol";
import {LPVotingPower} from "../../src/adapters/lp/LPVotingPower.sol";

import {GovernanceCore} from "../../src/core/GovernanceCore.sol";
import {ProposalTypes} from "../../src/core/ProposalTypes.sol";

import {MockLPFactory, MockLPToken} from "../mocks/MockLPFactory.sol";
import {MockAsset} from "../mocks/MockAsset.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";
import {MockGovernanceExecutor} from "../mocks/MockGovernanceExecutor.sol";
import {MockElectionKeyProvider} from "../mocks/MockElectionKeyProvider.sol";
import {PrivateVoting} from "../../src/zk/PrivateVoting.sol";
import {HonkVerifier} from "../../src/zk/PrivateVotingMembershipVerifier.sol";
import {IPrivateVoting} from "../../src/interfaces/IPrivateVoting.sol";
import {LibPoseidon2Yul} from "../../lib/poseidon2-evm/src/bn254/yul/LibPoseidon2Yul.sol";

contract GovernanceCoreTest is Test {
    uint64 internal constant MIN_POSITION_AGE = 30 days;
    uint256 internal constant MIN_SUPPORTER_VALUE = 500 ether;

    bytes32 internal constant PROPOSAL_HASH = keccak256("Change protocol parameters");

    string internal constant PROPOSAL_URI = "ipfs://twilight-proposal-001";

    uint256 internal constant TEST_ELECTION_KEY_X =
        0x2c39bbbde2d0ffcb5c4317dcbfa1771cf554a2f33c647446632fa707a5bf5f3f;
    uint256 internal constant TEST_ELECTION_KEY_Y =
        0x2b9c81935298af5ebe22f1a7279bb76781e6cadba3fb6c5c41ed942392dc687c;

    MockLPFactory internal factory;
    LPNFT internal portfolio;
    LPValuator internal valuator;
    LPVotingPower internal votingPower;
    GovernanceCore internal governance;
    MockGovernanceExecutor internal governanceExecutor;
    MockElectionKeyProvider internal electionKeyProvider;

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

        votingPower = new LPVotingPower(address(portfolio), address(valuator), address(0));
        portfolio.setAdapter(address(votingPower));
        valuator.setSnapshotCreator(address(votingPower));

        governance = new GovernanceCore(address(votingPower), MIN_SUPPORTER_VALUE);

        governanceExecutor = new MockGovernanceExecutor();

        governance.setGovernanceExecutor(address(governanceExecutor));

        votingPower.setGovernanceCore(address(governance));

        // -------------------------------------------------------------
        // LP portfolios
        // -------------------------------------------------------------

        // 250 LP = $10,000.
        _depositFor(proposer, 250 ether);

        // Each supporter has 12.5 LP = $500.
        for (uint256 i; i < 20; ++i) {
            supporters[i] = address(uint160(0x1000 + i));
            _depositFor(supporters[i], 12.5 ether);
        }

        // 100 LP = $4,000: below proposer minimum.
        _depositFor(weakProposer, 100 ether);

        // 5 LP = $200: below supporter minimum.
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

    function _memberCommitmentFor(uint256 proposalId, address participant) internal view returns (uint256) {
        uint256 modulus = governance.BN254_FIELD_MODULUS();

        uint256 memberSecret = uint256(keccak256(abi.encode("TWILIGHT_TEST_MEMBER", participant))) % (modulus - 1) + 1;

        uint256 nullifierSecret =
            uint256(keccak256(abi.encode("TWILIGHT_TEST_NULLIFIER", participant))) % (modulus - 1) + 1;

        uint256 secretCommitment = LibPoseidon2Yul.hash_3(1, memberSecret, nullifierSecret);

        uint256 context = governance.getMainDAOMemberContext(proposalId);

        return LibPoseidon2Yul.hash_3(2, secretCommitment, context);
    }

    function _registerForMainDAO(uint256 proposalId, address participant) internal {
        uint256 memberCommitment = _memberCommitmentFor(proposalId, participant);

        vm.prank(participant);
        governance.registerForMainDAO(proposalId, memberCommitment);
    }

    // ---------------------------------------------------------------------
    // Initial parameters
    // ---------------------------------------------------------------------

    function testInitialGovernanceParameters() public view {
        assertEq(governance.minProposerValue(), 5_000 ether);
        assertEq(governance.minParticipationAge(), 30 days);
        assertEq(governance.minSupporters(), 15);

        assertEq(governance.minimumSupporterValue(), MIN_SUPPORTER_VALUE);
    }

    // ---------------------------------------------------------------------
    // DAO parameter configuration
    // ---------------------------------------------------------------------

    function testGovernanceExecutorCanUpdateParameters() public {
        governanceExecutor.updateParameters(governance, 6_000 ether, 45 days, 18, 750 ether);

        assertEq(governance.minProposerValue(), 6_000 ether);
        assertEq(governance.minParticipationAge(), 45 days);
        assertEq(governance.minSupporters(), 18);

        assertEq(governance.minimumSupporterValue(), 750 ether);
    }

    function testOnlyGovernanceExecutorCanUpdateParameters() public {
        vm.expectPartialRevert(GovernanceCore.UnauthorizedGovernanceExecutor.selector);

        governance.updateGovernanceParameters(6_000 ether, 45 days, 18, 750 ether);
    }

    function testRejectsInvalidGovernanceParameters() public {
        vm.expectPartialRevert(GovernanceCore.InvalidGovernanceParameters.selector);

        governanceExecutor.updateParameters(governance, 0, 30 days, 15, 500 ether);

        vm.expectPartialRevert(GovernanceCore.InvalidGovernanceParameters.selector);

        governanceExecutor.updateParameters(governance, 5_000 ether, 0, 15, 500 ether);

        vm.expectPartialRevert(GovernanceCore.InvalidGovernanceParameters.selector);

        governanceExecutor.updateParameters(governance, 5_000 ether, 30 days, 0, 500 ether);

        vm.expectPartialRevert(GovernanceCore.InvalidGovernanceParameters.selector);

        governanceExecutor.updateParameters(governance, 5_000 ether, 30 days, 1_001, 500 ether);

        vm.expectPartialRevert(GovernanceCore.InvalidGovernanceParameters.selector);

        governanceExecutor.updateParameters(governance, 5_000 ether, 30 days, 15, 0);
    }

    function testGovernanceExecutorCanOnlyBeConfiguredOnce() public {
        MockGovernanceExecutor anotherExecutor = new MockGovernanceExecutor();

        vm.expectPartialRevert(GovernanceCore.GovernanceExecutorAlreadySet.selector);

        governance.setGovernanceExecutor(address(anotherExecutor));
    }

    function testProposalKeepsItsOriginalGovernanceParameters() public {
        uint256 proposalId = _createProposal();

        governanceExecutor.updateParameters(governance, 6_000 ether, 45 days, 18, 750 ether);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.minimumProposerValue, 5_000 ether);
        assertEq(proposal.minimumParticipationAge, 30 days);
        assertEq(proposal.requiredSupporters, 15);

        assertEq(proposal.minimumSupporterValue, MIN_SUPPORTER_VALUE);

        // Current parameters have changed.
        assertEq(governance.minProposerValue(), 6_000 ether);
        assertEq(governance.minParticipationAge(), 45 days);
        assertEq(governance.minSupporters(), 18);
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

        assertEq(proposal.minimumProposerValue, 5_000 ether);
        assertEq(proposal.minimumParticipationAge, 30 days);
        assertEq(proposal.requiredSupporters, 15);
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

    // ---------------------------------------------------------------------
    // PreDAO finalization
    // ---------------------------------------------------------------------

    function testPreDAOPassesWithFifteenDistinctSupporters() public {
        uint256 proposalId = _createProposal();

        _supportAll(proposalId, 15);

        ProposalTypes.Proposal memory activeProposal = governance.getProposal(proposalId);

        assertEq(activeProposal.supporterCount, 15);

        vm.warp(activeProposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        ProposalTypes.Proposal memory finalizedProposal = governance.getProposal(proposalId);

        assertEq(uint256(finalizedProposal.status), uint256(ProposalTypes.Status.PreDAOPassed));

        assertEq(finalizedProposal.mainDaoStartsAt, activeProposal.preDaoEndsAt + 3 days);
    }

    function testPreDAOFailsWithFourteenSupporters() public {
        uint256 proposalId = _createProposal();

        _supportAll(proposalId, 14);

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

    function testProposalLocksPoolWhitelistUntilPreDAODeadline() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        uint64 deadline = proposal.preDaoEndsAt;

        assertEq(portfolio.configurationLockedUntil(), deadline);

        vm.expectPartialRevert(LPNFT.ConfigurationLocked.selector);

        portfolio.setPoolWhitelisted(address(pool), false);

        // No finalization is required to unlock configuration.
        vm.warp(deadline);

        portfolio.setPoolWhitelisted(address(pool), false);

        assertFalse(portfolio.isPoolWhitelisted(address(pool)));
    }

    function testProposalLocksAssetConfigurationUntilPreDAODeadline() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        MockV3Aggregator replacementFeed = new MockV3Aggregator(8, 210_000_000_000);

        vm.expectPartialRevert(LPValuator.ConfigurationLocked.selector);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        vm.warp(proposal.preDaoEndsAt);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        (address configuredFeed,,,,) = valuator.assetConfigs(address(weth));

        assertEq(configuredFeed, address(replacementFeed));
    }

    function testProposalLocksSnapshotCreatorUntilPreDAODeadline() public {
        _createProposal();

        MockLPFactory replacement = new MockLPFactory();

        vm.expectPartialRevert(LPValuator.ConfigurationLocked.selector);

        valuator.setSnapshotCreator(address(replacement));
    }

    function testSecondPreDAOExtendsConfigurationLock() public {
        address secondProposer = makeAddr("secondProposer");

        // Deposit before maturity so the second proposer is eligible.
        _depositFor(secondProposer, 250 ether);

        uint256 firstProposalId = _createProposal();

        ProposalTypes.Proposal memory firstProposal = governance.getProposal(firstProposalId);

        uint64 firstDeadline = firstProposal.preDaoEndsAt;

        // Create the second proposal 12 hours later.
        vm.warp(block.timestamp + 12 hours);

        ethUsdFeed.setAnswer(200_000_000_000);
        usdcUsdFeed.setAnswer(100_000_000);

        vm.prank(secondProposer);

        uint256 secondProposalId =
            governance.createProposal(keccak256("Second proposal"), "ipfs://twilight-proposal-002");

        ProposalTypes.Proposal memory secondProposal = governance.getProposal(secondProposalId);

        assertGt(secondProposal.preDaoEndsAt, firstDeadline);

        assertEq(portfolio.configurationLockedUntil(), secondProposal.preDaoEndsAt);
        assertEq(valuator.configurationLockedUntil(), secondProposal.preDaoEndsAt);
    }

    function testMainDAODelayStartsFromActualFinalizationTime() public {
        uint256 proposalId = _createProposal();

        _supportAll(proposalId, 15);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        uint64 finalizationTime = proposal.preDaoEndsAt + 12 hours;

        vm.warp(finalizationTime);

        governance.finalizePreDAO(proposalId);

        ProposalTypes.Proposal memory finalizedProposal = governance.getProposal(proposalId);

        assertEq(finalizedProposal.mainDaoStartsAt, finalizationTime + 3 days);

        assertEq(uint256(finalizedProposal.status), uint256(ProposalTypes.Status.PreDAOPassed));
    }

    // ---------------------------------------------------------------------
    // Main DAO registration
    // ---------------------------------------------------------------------

    function _startMainDAORegistration() internal returns (uint256 proposalId) {
        proposalId = _createProposal();

        _supportAll(proposalId, 15);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoStartsAt);

        // Refresh feeds before creating the Main DAO snapshot.
        ethUsdFeed.setAnswer(200_000_000_000);
        usdcUsdFeed.setAnswer(100_000_000);

        governance.startMainDAORegistration(proposalId);
    }

    function _closeMainDAORegistration(uint256 proposalId) internal {
        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoRegistrationEndsAt);

        governance.closeMainDAORegistration(proposalId);
    }

    function testCannotStartMainDAORegistrationBeforeDelay() public {
        uint256 proposalId = _createProposal();

        _supportAll(proposalId, 15);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        vm.expectPartialRevert(GovernanceCore.MainDAOStartNotReached.selector);

        governance.startMainDAORegistration(proposalId);
    }

    function testStartsMainDAORegistrationWithSharedSnapshot() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.MainDAORegistration));

        assertTrue(proposal.mainDaoConfigurationSnapshotId != bytes32(0));

        assertTrue(valuator.configurationSnapshotExists(proposal.mainDaoConfigurationSnapshotId));

        // The valuation snapshot must not exist until registration closes.
        assertEq(proposal.mainDaoSnapshotId, bytes32(0));
        assertEq(proposal.mainDaoSnapshotTimestamp, 0);

        assertEq(proposal.mainDaoRegistrationStartedAt, uint64(block.timestamp));

        assertEq(
            proposal.mainDaoRegistrationEndsAt, uint64(block.timestamp + governance.MAIN_DAO_REGISTRATION_DURATION())
        );

        assertEq(proposal.registeredParticipantCount, 0);
        assertEq(proposal.finalizedParticipantCount, 0);
        assertEq(proposal.eligibleParticipantCount, 0);
    }

    function testMultipleParticipantsRegisterAgainstSameSnapshot() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        vm.warp(block.timestamp + 1 hours);

        _registerForMainDAO(proposalId, supporters[1]);

        uint256 firstTokenId = portfolio.portfolioOf(supporters[0]);
        uint256 secondTokenId = portfolio.portfolioOf(supporters[1]);

        ProposalTypes.MainDAORegistration memory firstRegistration =
            governance.getMainDAORegistration(proposalId, bytes32(firstTokenId));

        ProposalTypes.MainDAORegistration memory secondRegistration =
            governance.getMainDAORegistration(proposalId, bytes32(secondTokenId));

        assertTrue(firstRegistration.registered);
        assertTrue(secondRegistration.registered);

        assertTrue(firstRegistration.participationSnapshotId != bytes32(0));
        assertTrue(secondRegistration.participationSnapshotId != bytes32(0));

        assertTrue(firstRegistration.participationSnapshotId != secondRegistration.participationSnapshotId);

        assertEq(firstRegistration.participant, supporters[0]);
        assertEq(secondRegistration.participant, supporters[1]);

        // Eligibility is not calculated during registration.
        assertEq(firstRegistration.eligibleValue, 0);
        assertEq(secondRegistration.eligibleValue, 0);

        assertFalse(firstRegistration.finalized);
        assertFalse(secondRegistration.finalized);

        assertEq(governance.getProposal(proposalId).mainDaoSnapshotId, bytes32(0));
        assertEq(governance.getProposal(proposalId).registeredParticipantCount, 2);

        _closeMainDAORegistration(proposalId);

        ProposalTypes.Proposal memory closedProposal = governance.getProposal(proposalId);

        assertTrue(closedProposal.mainDaoSnapshotId != bytes32(0));
        assertTrue(valuator.snapshotExists(closedProposal.mainDaoSnapshotId));

        assertEq(closedProposal.mainDaoSnapshotTimestamp, valuator.snapshotTimestamp(closedProposal.mainDaoSnapshotId));

        // Process only one participant in this batch.
        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.Proposal memory partiallyFinalized = governance.getProposal(proposalId);

        assertEq(uint256(partiallyFinalized.status), uint256(ProposalTypes.Status.MainDAORegistrationFinalizing));

        assertEq(partiallyFinalized.finalizedParticipantCount, 1);
        assertEq(partiallyFinalized.eligibleParticipantCount, 1);
        assertEq(partiallyFinalized.finalizationCursor, 1);

        firstRegistration = governance.getMainDAORegistration(proposalId, bytes32(firstTokenId));

        assertTrue(firstRegistration.finalized);
        assertTrue(firstRegistration.eligible);
        assertEq(firstRegistration.eligibleValue, 500 ether);

        // The second participant is still pending.
        secondRegistration = governance.getMainDAORegistration(proposalId, bytes32(secondTokenId));

        assertFalse(secondRegistration.finalized);
        assertEq(portfolio.activeSnapshotLockCount(secondTokenId), 1);

        // Continue with the next batch.
        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.Proposal memory finalizedProposal = governance.getProposal(proposalId);

        assertEq(uint256(finalizedProposal.status), uint256(ProposalTypes.Status.MainDAORegistrationFinalized));

        assertEq(finalizedProposal.finalizedParticipantCount, 2);
        assertEq(finalizedProposal.eligibleParticipantCount, 2);
        assertEq(finalizedProposal.finalizationCursor, 2);

        secondRegistration = governance.getMainDAORegistration(proposalId, bytes32(secondTokenId));

        assertTrue(secondRegistration.finalized);
        assertTrue(secondRegistration.eligible);
        assertEq(secondRegistration.eligibleValue, 500 ether);

        assertEq(portfolio.activeSnapshotLockCount(firstTokenId), 0);
        assertEq(portfolio.activeSnapshotLockCount(secondTokenId), 0);
    }

    function testRegistrationLocksPortfolioUntilFinalization() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        uint256 tokenId = portfolio.portfolioOf(supporters[0]);

        _registerForMainDAO(proposalId, supporters[0]);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);

        vm.expectPartialRevert(LPNFT.PortfolioSnapshotLocked.selector);

        vm.prank(supporters[0]);
        portfolio.withdrawLP(tokenId, address(pool), 1 ether);

        vm.warp(proposal.mainDaoRegistrationEndsAt);

        // The registration deadline alone must not release the lock.
        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);

        vm.expectPartialRevert(LPNFT.PortfolioSnapshotLocked.selector);

        vm.prank(supporters[0]);
        portfolio.withdrawLP(tokenId, address(pool), 1 ether);

        governance.closeMainDAORegistration(proposalId);

        // Closing registration creates the valuation snapshot, but does not
        // release the participant's lock.
        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);

        vm.expectPartialRevert(LPNFT.PortfolioSnapshotLocked.selector);

        vm.prank(supporters[0]);
        portfolio.withdrawLP(tokenId, address(pool), 1 ether);

        governance.finalizeMainDAORegistration(proposalId, 1);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 0);

        // Only finalization releases the participant's specific snapshot lock.
        vm.prank(supporters[0]);
        portfolio.withdrawLP(tokenId, address(pool), 1 ether);
    }

    function testRejectsParticipantBelowMinimumRegistrationValue() public {
        uint256 proposalId = _startMainDAORegistration();

        // Registration captures the portfolio without prematurely evaluating value.
        _registerForMainDAO(proposalId, weakSupporter);

        uint256 tokenId = portfolio.portfolioOf(weakSupporter);

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, bytes32(tokenId));

        assertTrue(registration.registered);
        assertFalse(registration.finalized);

        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        registration = governance.getMainDAORegistration(proposalId, bytes32(tokenId));

        assertTrue(registration.finalized);
        assertFalse(registration.eligible);
        assertEq(registration.eligibleValue, 200 ether);

        ProposalTypes.Proposal memory finalizedProposal = governance.getProposal(proposalId);

        assertEq(finalizedProposal.registeredParticipantCount, 1);
        assertEq(finalizedProposal.finalizedParticipantCount, 1);
        assertEq(finalizedProposal.eligibleParticipantCount, 0);

        assertEq(portfolio.activeSnapshotLockCount(tokenId), 0);
    }

    function testRejectsDuplicateMainDAORegistration() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        uint256 tokenId = portfolio.portfolioOf(supporters[0]);

        vm.expectPartialRevert(GovernanceCore.AlreadyRegisteredForMainDAO.selector);

        vm.prank(supporters[0]);
        governance.registerForMainDAO(proposalId, 1);

        assertTrue(governance.hasRegisteredForMainDAO(proposalId, bytes32(tokenId)));
    }

    function testCannotRegisterAfterRegistrationDeadline() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoRegistrationEndsAt);

        vm.expectPartialRevert(GovernanceCore.RegistrationNotActive.selector);

        vm.prank(supporters[0]);
        governance.registerForMainDAO(proposalId, 1);
    }

    function testCannotCloseRegistrationBeforeDeadline() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.expectPartialRevert(GovernanceCore.RegistrationStillActive.selector);

        governance.closeMainDAORegistration(proposalId);

        assertEq(uint256(governance.getProposal(proposalId).status), uint256(ProposalTypes.Status.MainDAORegistration));
    }

    function testClosesRegistrationAfterDeadline() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        _registerForMainDAO(proposalId, supporters[0]);

        vm.warp(proposal.mainDaoRegistrationEndsAt);

        governance.closeMainDAORegistration(proposalId);

        ProposalTypes.Proposal memory closedProposal = governance.getProposal(proposalId);

        assertEq(uint256(closedProposal.status), uint256(ProposalTypes.Status.MainDAORegistrationClosed));

        assertEq(closedProposal.registeredParticipantCount, 1);
    }

    function testCannotStartMainDAORegistrationForFailedPreDAO() public {
        uint256 proposalId = _createProposal();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.preDaoEndsAt);

        governance.finalizePreDAO(proposalId);

        assertEq(uint256(governance.getProposal(proposalId).status), uint256(ProposalTypes.Status.PreDAOFailed));

        vm.expectPartialRevert(GovernanceCore.ProposalNotActive.selector);

        governance.startMainDAORegistration(proposalId);
    }

    function testCannotStartMainDAORegistrationTwice() public {
        uint256 proposalId = _startMainDAORegistration();

        vm.expectPartialRevert(GovernanceCore.ProposalNotActive.selector);

        governance.startMainDAORegistration(proposalId);
    }

    function testRejectsAddressWithoutPortfolioDuringRegistration() public {
        uint256 proposalId = _startMainDAORegistration();

        address stranger = makeAddr("registrationStranger");

        vm.expectPartialRevert(GovernanceCore.NoParticipation.selector);

        vm.prank(stranger);
        governance.registerForMainDAO(proposalId, 1);
    }

    function testRegistrationUsesImmutableSnapshotAfterFeedUpdate() public {
        uint256 proposalId = _startMainDAORegistration();

        // The original feed receives a newer price during registration.
        ethUsdFeed.setAnswer(300_000_000_000);

        // A different feed is configured after the configuration snapshot.
        MockV3Aggregator replacementFeed = new MockV3Aggregator(8, 400_000_000_000);

        valuator.setAssetConfig(address(weth), address(replacementFeed), 1 days);

        _registerForMainDAO(proposalId, supporters[0]);

        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertTrue(valuator.snapshotExists(proposal.mainDaoSnapshotId));

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(supporters[0])));

        assertTrue(registration.finalized);
        assertTrue(registration.eligible);

        // The original feed ($3,000) was pinned.
        // The replacement feed ($4,000) was ignored.
        // Pool value = $50,000; 12.5 / 1,000 LP = 1.25%; result = $625.
        assertEq(registration.eligibleValue, 625 ether);
    }

    function testRegistrationUsesSnapshotWhitelistAfterWhitelistChange() public {
        uint256 proposalId = _startMainDAORegistration();

        // Remove the pool after the configuration snapshot was created.
        portfolio.setPoolWhitelisted(address(pool), false);

        _registerForMainDAO(proposalId, supporters[0]);

        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertTrue(valuator.poolIncludedInSnapshot(proposal.mainDaoSnapshotId, address(pool)));

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(supporters[0])));

        assertTrue(registration.finalized);
        assertTrue(registration.eligible);
        assertEq(registration.eligibleValue, 500 ether);
    }

    function testCannotFinalizeBeforeRegistrationCloses() public {
        uint256 proposalId = _startMainDAORegistration();

        vm.expectPartialRevert(GovernanceCore.RegistrationFinalizationNotActive.selector);

        governance.finalizeMainDAORegistration(proposalId, 1);
    }

    function testRejectsInvalidFinalizationBatchSize() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        _closeMainDAORegistration(proposalId);

        // Read the limit before setting the revert expectations.
        uint32 maxBatchSize = governance.MAX_FINALIZATION_BATCH_SIZE();

        vm.expectPartialRevert(GovernanceCore.InvalidFinalizationBatchSize.selector);

        governance.finalizeMainDAORegistration(proposalId, 0);

        vm.expectPartialRevert(GovernanceCore.InvalidFinalizationBatchSize.selector);

        governance.finalizeMainDAORegistration(proposalId, maxBatchSize + 1);
    }

    function testEmptyRegistrationIsFinalizedOnClose() public {
        uint256 proposalId = _startMainDAORegistration();

        _closeMainDAORegistration(proposalId);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.MainDAORegistrationFinalized));

        assertTrue(proposal.mainDaoSnapshotId != bytes32(0));
        assertEq(proposal.registeredParticipantCount, 0);
        assertEq(proposal.finalizedParticipantCount, 0);
        assertEq(proposal.eligibleParticipantCount, 0);
    }

    function testValuationSnapshotCapturesPoolStateAtRegistrationClose() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        // Change pool reserves after configuration capture and before valuation.
        pool.setReserves(uint112(20 ether), uint112(20_000 * 1e6));

        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        LPValuator.PoolSnapshot memory poolSnapshot =
            valuator.getPoolSnapshot(proposal.mainDaoSnapshotId, address(pool));

        assertEq(poolSnapshot.reserve0, 20 ether);
        assertEq(poolSnapshot.reserve1, 20_000 * 1e6);

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(supporters[0])));

        // $60,000 pool value * 1.25% ownership = $750.
        assertEq(registration.eligibleValue, 750 ether);
        assertTrue(registration.eligible);
    }

    function testRegisteredParticipationIdsAreEnumerable() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        _registerForMainDAO(proposalId, supporters[1]);

        bytes32[] memory participationIds = governance.getMainDAORegistrationParticipationIds(proposalId);

        assertEq(participationIds.length, 2);

        assertEq(participationIds[0], bytes32(portfolio.portfolioOf(supporters[0])));
        assertEq(participationIds[1], bytes32(portfolio.portfolioOf(supporters[1])));
    }

    function testOracleFailureCanAbortRegistrationAndReleaseLocksInBatches() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        _registerForMainDAO(proposalId, supporters[1]);

        uint256 firstTokenId = portfolio.portfolioOf(supporters[0]);
        uint256 secondTokenId = portfolio.portfolioOf(supporters[1]);

        ProposalTypes.MainDAORegistration memory firstRegistration =
            governance.getMainDAORegistration(proposalId, bytes32(firstTokenId));

        ProposalTypes.MainDAORegistration memory secondRegistration =
            governance.getMainDAORegistration(proposalId, bytes32(secondTokenId));

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        // Advance beyond the oracle's configured 1-day staleness limit.
        vm.warp(proposal.mainDaoRegistrationEndsAt + 1);

        assertEq(portfolio.activeSnapshotLockCount(firstTokenId), 1);
        assertEq(portfolio.activeSnapshotLockCount(secondTokenId), 1);

        // Normal closure must fail while the feeds are stale.
        vm.expectRevert();
        governance.closeMainDAORegistration(proposalId);

        // The fallback detects the same failure and enters the aborting phase.
        governance.beginMainDAORegistrationAbort(proposalId);

        proposal = governance.getProposal(proposalId);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.MainDAORegistrationAborting));

        // Starting the abort does not release all locks immediately.
        assertEq(portfolio.activeSnapshotLockCount(firstTokenId), 1);
        assertEq(portfolio.activeSnapshotLockCount(secondTokenId), 1);

        // Process the first participant.
        governance.abortMainDAORegistrationBatch(proposalId, 1);

        assertEq(governance.mainDAORegistrationAbortCursor(proposalId), 1);

        assertEq(portfolio.activeSnapshotLockCount(firstTokenId), 0);
        assertEq(portfolio.activeSnapshotLockCount(secondTokenId), 1);

        firstRegistration = governance.getMainDAORegistration(proposalId, bytes32(firstTokenId));

        assertTrue(firstRegistration.aborted);
        assertFalse(firstRegistration.finalized);

        LPVotingPower.ParticipationSnapshot memory firstSnapshot =
            votingPower.getParticipationSnapshot(firstRegistration.participationSnapshotId);

        assertTrue(firstSnapshot.aborted);
        assertFalse(firstSnapshot.finalized);

        // Process the second participant.
        governance.abortMainDAORegistrationBatch(proposalId, 1);

        proposal = governance.getProposal(proposalId);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.MainDAORegistrationAborted));

        assertEq(governance.mainDAORegistrationAbortCursor(proposalId), 2);

        assertEq(portfolio.activeSnapshotLockCount(firstTokenId), 0);
        assertEq(portfolio.activeSnapshotLockCount(secondTokenId), 0);

        secondRegistration = governance.getMainDAORegistration(proposalId, bytes32(secondTokenId));

        assertTrue(secondRegistration.aborted);
        assertFalse(secondRegistration.finalized);

        assertEq(proposal.finalizedParticipantCount, 0);
        assertEq(proposal.eligibleParticipantCount, 0);

        // A completed abort cannot be processed again.
        vm.expectPartialRevert(GovernanceCore.RegistrationAbortNotActive.selector);

        governance.abortMainDAORegistrationBatch(proposalId, 1);

        // The participant can withdraw again after their lock is released.
        vm.prank(supporters[0]);
        portfolio.withdrawLP(firstTokenId, address(pool), 1 ether);
    }

    function testBeginAbortClosesNormallyWhenValuationSnapshotIsAvailable() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        uint256 tokenId = portfolio.portfolioOf(supporters[0]);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoRegistrationEndsAt + 1);

        // Feed is refreshed before the fallback attempt.
        ethUsdFeed.setAnswer(200_000_000_000);
        usdcUsdFeed.setAnswer(100_000_000);

        governance.beginMainDAORegistrationAbort(proposalId);

        proposal = governance.getProposal(proposalId);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.MainDAORegistrationClosed));

        assertTrue(proposal.mainDaoSnapshotId != bytes32(0));
        assertTrue(valuator.snapshotExists(proposal.mainDaoSnapshotId));

        // Normal closure leaves the participant locked until finalization.
        assertEq(portfolio.activeSnapshotLockCount(tokenId), 1);

        vm.expectPartialRevert(GovernanceCore.RegistrationAbortNotActive.selector);

        governance.abortMainDAORegistrationBatch(proposalId, 1);
    }

    function testCannotBeginAbortBeforeRegistrationDeadline() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.expectPartialRevert(GovernanceCore.RegistrationStillActive.selector);

        governance.beginMainDAORegistrationAbort(proposalId);
    }

    function testRejectsInvalidAbortBatchSize() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoRegistrationEndsAt + 1);

        governance.beginMainDAORegistrationAbort(proposalId);

        uint32 maxBatchSize = governance.MAX_FINALIZATION_BATCH_SIZE();

        vm.expectPartialRevert(GovernanceCore.InvalidFinalizationBatchSize.selector);

        governance.abortMainDAORegistrationBatch(proposalId, 0);

        vm.expectPartialRevert(GovernanceCore.InvalidFinalizationBatchSize.selector);

        governance.abortMainDAORegistrationBatch(proposalId, maxBatchSize + 1);
    }

    function testEmptyFailedRegistrationIsAbortedImmediately() public {
        uint256 proposalId = _startMainDAORegistration();

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoRegistrationEndsAt + 1);

        governance.beginMainDAORegistrationAbort(proposalId);

        proposal = governance.getProposal(proposalId);

        assertEq(uint256(proposal.status), uint256(ProposalTypes.Status.MainDAORegistrationAborted));

        assertEq(proposal.registeredParticipantCount, 0);
        assertEq(proposal.finalizedParticipantCount, 0);
        assertEq(proposal.eligibleParticipantCount, 0);

        assertEq(governance.mainDAORegistrationAbortCursor(proposalId), 0);
    }

    function _expectedEmptyMerkleRoot() internal pure returns (uint256 root) {
        root = LibPoseidon2Yul.hash_3(6, 0, 0);

        for (uint256 i; i < 10; ++i) {
            root = LibPoseidon2Yul.hash_3(5, root, root);
        }
    }

    function testMerkleRootMatchesSingleEligibleLeafAndWeight() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);
        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(supporters[0])));

        uint256 weight = Math.sqrt(registration.eligibleValue * 1e18);

        uint256 expectedRoot = LibPoseidon2Yul.hash_3(4, registration.memberCommitment, weight);

        uint256 zero = LibPoseidon2Yul.hash_3(6, 0, 0);

        for (uint256 i; i < 10; ++i) {
            expectedRoot = LibPoseidon2Yul.hash_3(5, expectedRoot, zero);
            zero = LibPoseidon2Yul.hash_3(5, zero, zero);
        }

        assertTrue(registration.eligible);
        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 1);
        assertEq(governance.mainDAOMerkleRoot(proposalId), expectedRoot);
    }

    function testNonEligibleParticipantDoesNotEnterMerkleTree() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, weakSupporter);
        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(weakSupporter)));

        assertTrue(registration.finalized);
        assertFalse(registration.eligible);
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 0);
        assertEq(governance.mainDAOMerkleRoot(proposalId), _expectedEmptyMerkleRoot());
        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
    }

    function testMixedRegistrationAddsOnlyEligibleMembersToMerkleTree() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);
        _registerForMainDAO(proposalId, weakSupporter);

        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 2);

        ProposalTypes.MainDAORegistration memory eligibleRegistration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(supporters[0])));

        ProposalTypes.MainDAORegistration memory ineligibleRegistration =
            governance.getMainDAORegistration(proposalId, bytes32(portfolio.portfolioOf(weakSupporter)));

        assertTrue(eligibleRegistration.finalized);
        assertTrue(eligibleRegistration.eligible);
        assertEq(eligibleRegistration.eligibleValue, 500 ether);

        assertTrue(ineligibleRegistration.finalized);
        assertFalse(ineligibleRegistration.eligible);
        assertEq(ineligibleRegistration.eligibleValue, 200 ether);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(proposal.registeredParticipantCount, 2);
        assertEq(proposal.finalizedParticipantCount, 2);
        assertEq(proposal.eligibleParticipantCount, 1);

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 1);

        uint256 weight = Math.sqrt(eligibleRegistration.eligibleValue * 1e18);

        uint256 expectedRoot = LibPoseidon2Yul.hash_3(4, eligibleRegistration.memberCommitment, weight);

        uint256 zero = LibPoseidon2Yul.hash_3(6, 0, 0);

        for (uint256 i; i < 10; ++i) {
            expectedRoot = LibPoseidon2Yul.hash_3(5, expectedRoot, zero);
            zero = LibPoseidon2Yul.hash_3(5, zero, zero);
        }

        assertEq(governance.mainDAOMerkleRoot(proposalId), expectedRoot);
    }

    function testMerkleRootIsNotFinalizedUntilAllBatchesComplete() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);
        _registerForMainDAO(proposalId, supporters[1]);

        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);

        assertFalse(governance.mainDAOMerkleRootFinalized(proposalId));

        governance.finalizeMainDAORegistration(proposalId, 1);

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 2);
    }

    function testEmptyRegistrationFinalizesCanonicalMerkleRoot() public {
        uint256 proposalId = _startMainDAORegistration();

        _closeMainDAORegistration(proposalId);

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 0);
        assertEq(governance.mainDAOMerkleRoot(proposalId), _expectedEmptyMerkleRoot());
    }

    function testRejectsDuplicateMemberCommitment() public {
        uint256 proposalId = _startMainDAORegistration();

        uint256 commitment = _memberCommitmentFor(proposalId, supporters[0]);

        vm.prank(supporters[0]);
        governance.registerForMainDAO(proposalId, commitment);

        vm.expectPartialRevert(GovernanceCore.DuplicateMemberCommitment.selector);
        vm.prank(supporters[1]);
        governance.registerForMainDAO(proposalId, commitment);
    }

    function testRejectsInvalidMemberCommitments() public {
        uint256 proposalId = _startMainDAORegistration();

        vm.expectPartialRevert(GovernanceCore.InvalidMemberCommitment.selector);
        vm.prank(supporters[0]);
        governance.registerForMainDAO(proposalId, 0);

        uint256 modulus = governance.BN254_FIELD_MODULUS();

        vm.expectPartialRevert(GovernanceCore.InvalidMemberCommitment.selector);
        vm.prank(supporters[0]);
        governance.registerForMainDAO(proposalId, modulus);
    }

    function testAbortedRegistrationDoesNotFinalizeMerkleRoot() public {
        uint256 proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, supporters[0]);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        // Make the oracle price stale.
        vm.warp(proposal.mainDaoRegistrationEndsAt + 1);

        governance.beginMainDAORegistrationAbort(proposalId);

        assertEq(
            uint256(governance.getProposal(proposalId).status),
            uint256(ProposalTypes.Status.MainDAORegistrationAborting)
        );

        governance.abortMainDAORegistrationBatch(proposalId, 1);

        assertEq(
            uint256(governance.getProposal(proposalId).status), uint256(ProposalTypes.Status.MainDAORegistrationAborted)
        );

        assertFalse(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 0);
        assertEq(governance.mainDAOMerkleRoot(proposalId), 0);
    }
    


    function _configureElectionKeyProvider() internal {
        electionKeyProvider = new MockElectionKeyProvider();
        governance.setElectionKeyProvider(address(electionKeyProvider));
    }

    function _prepareMainDAOWithParticipant(address participant)
        internal
        returns (uint256 proposalId)
    {
        proposalId = _startMainDAORegistration();

        _registerForMainDAO(proposalId, participant);
        _closeMainDAORegistration(proposalId);

        governance.finalizeMainDAORegistration(proposalId, 1);
    }

    function _startMainDAVotingWithParticipant(address participant)
        internal
        returns (uint256 proposalId)
    {
        _configureElectionKeyProvider();

        proposalId = _prepareMainDAOWithParticipant(participant);

        electionKeyProvider.setElectionPublicKey(
            proposalId,
            TEST_ELECTION_KEY_X,
            TEST_ELECTION_KEY_Y
        );

        governance.startMainDAVoting(proposalId);
    }

    function testCannotStartMainDAVotingBeforeRegistrationFinalizes() public {
        _configureElectionKeyProvider();

        uint256 proposalId = _startMainDAORegistration();

        electionKeyProvider.setElectionPublicKey(
            proposalId,
            TEST_ELECTION_KEY_X,
            TEST_ELECTION_KEY_Y
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceCore.MainDAORegistrationNotFinalized.selector,
                proposalId
            )
        );

        governance.startMainDAVoting(proposalId);
    }

    function testCannotStartMainDAVotingWithoutEligibleParticipants() public {
        _configureElectionKeyProvider();

        uint256 proposalId = _startMainDAORegistration();

        _closeMainDAORegistration(proposalId);

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 0);

        electionKeyProvider.setElectionPublicKey(
            proposalId,
            TEST_ELECTION_KEY_X,
            TEST_ELECTION_KEY_Y
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceCore.NoEligibleMainDAOParticipants.selector,
                proposalId
            )
        );

        governance.startMainDAVoting(proposalId);
    }

    function testCannotStartMainDAVotingWithoutElectionKeyProvider() public {
        uint256 proposalId = _prepareMainDAOWithParticipant(supporters[0]);

        vm.expectRevert(
            GovernanceCore.ElectionKeyProviderNotConfigured.selector
        );

        governance.startMainDAVoting(proposalId);
    }

    function testCannotStartMainDAVotingWhenElectionKeyIsUnavailable() public {
        _configureElectionKeyProvider();

        uint256 proposalId = _prepareMainDAOWithParticipant(supporters[0]);

        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceCore.ElectionKeyUnavailable.selector,
                proposalId
            )
        );

        governance.startMainDAVoting(proposalId);
    }

    function testRejectsZeroElectionPublicKey() public {
        _configureElectionKeyProvider();

        uint256 proposalId = _prepareMainDAOWithParticipant(supporters[0]);

        electionKeyProvider.setElectionPublicKey(proposalId, 0, 0);

        vm.expectRevert(GovernanceCore.InvalidElectionPublicKey.selector);

        governance.startMainDAVoting(proposalId);
    }

    function testRejectsOutOfRangeElectionPublicKey() public {
        _configureElectionKeyProvider();

        uint256 proposalId = _prepareMainDAOWithParticipant(supporters[0]);

        electionKeyProvider.setElectionPublicKey(
            proposalId,
            governance.BN254_FIELD_MODULUS(),
            1
        );

        vm.expectRevert(GovernanceCore.InvalidElectionPublicKey.selector);

        governance.startMainDAVoting(proposalId);
    }

    function testStartsMainDAVotingAndSnapshotsElectionKey() public {
        _configureElectionKeyProvider();

        uint256 proposalId = _prepareMainDAOWithParticipant(supporters[0]);

        electionKeyProvider.setElectionPublicKey(
            proposalId,
            TEST_ELECTION_KEY_X,
            TEST_ELECTION_KEY_Y
        );

        uint64 expectedStart = uint64(block.timestamp);

        governance.startMainDAVoting(proposalId);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        assertEq(
            uint256(proposal.status),
            uint256(ProposalTypes.Status.MainDAVoting)
        );

        assertEq(proposal.mainDaoEncryptionKeyX, TEST_ELECTION_KEY_X);
        assertEq(proposal.mainDaoEncryptionKeyY, TEST_ELECTION_KEY_Y);

        assertEq(uint256(proposal.mainDaoVotingStartedAt), uint256(expectedStart));

        assertEq(
            uint256(proposal.mainDaoVotingEndsAt),
            uint256(expectedStart) + uint256(governance.MAIN_DAO_VOTING_DURATION())
        );

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 1);
        assertEq(proposal.eligibleParticipantCount, 1);

        // Changing the provider must not change the key already stored in the proposal.
        electionKeyProvider.setElectionPublicKey(proposalId, 3, 4);

        proposal = governance.getProposal(proposalId);

        assertEq(proposal.mainDaoEncryptionKeyX, TEST_ELECTION_KEY_X);
        assertEq(proposal.mainDaoEncryptionKeyY, TEST_ELECTION_KEY_Y);
    }

    function testCannotStartMainDAVotingTwice() public {
        uint256 proposalId = _startMainDAVotingWithParticipant(supporters[0]);

        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceCore.MainDAORegistrationNotFinalized.selector,
                proposalId
            )
        );

        governance.startMainDAVoting(proposalId);
    }

    function testCannotCloseMainDAVotingBeforeDeadline() public {
        uint256 proposalId = _startMainDAVotingWithParticipant(supporters[0]);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceCore.VotingStillActive.selector,
                proposal.mainDaoVotingEndsAt
            )
        );

        governance.closeMainDAVoting(proposalId);
    }

    function testClosesMainDAVotingAtDeadline() public {
        uint256 proposalId = _startMainDAVotingWithParticipant(supporters[0]);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoVotingEndsAt);

        governance.closeMainDAVoting(proposalId);

        proposal = governance.getProposal(proposalId);

        assertEq(
            uint256(proposal.status),
            uint256(ProposalTypes.Status.MainDAVotingClosed)
        );
    }

    function testCannotCloseMainDAVotingTwice() public {
        uint256 proposalId = _startMainDAVotingWithParticipant(supporters[0]);

        ProposalTypes.Proposal memory proposal = governance.getProposal(proposalId);

        vm.warp(proposal.mainDaoVotingEndsAt);

        governance.closeMainDAVoting(proposalId);

        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceCore.VotingNotActive.selector,
                proposalId
            )
        );

        governance.closeMainDAVoting(proposalId);
    }

    function _prepareRealPrivateVotingState() internal returns (uint256 proposalId, uint256 context, uint256 nullifier, uint256 votingWeight ){
        uint256 memberSecret = 7;
        uint256 nullifierSecret = 11;

        proposalId = _startMainDAORegistration();

        context = governance.getMainDAOMemberContext(proposalId);

        uint256 secretCommitment =
            LibPoseidon2Yul.hash_3(1, memberSecret, nullifierSecret);

        uint256 memberCommitment =
            LibPoseidon2Yul.hash_3(2, secretCommitment, context);

        nullifier =
            LibPoseidon2Yul.hash_3(3, nullifierSecret, context);

        vm.prank(supporters[0]);
        governance.registerForMainDAO(proposalId, memberCommitment);

        _closeMainDAORegistration(proposalId);
        governance.finalizeMainDAORegistration(proposalId, 1);

        bytes32 participationId =
            bytes32(portfolio.portfolioOf(supporters[0]));

        ProposalTypes.MainDAORegistration memory registration =
            governance.getMainDAORegistration(proposalId, participationId);

        assertTrue(registration.registered);
        assertTrue(registration.finalized);
        assertTrue(registration.eligible);

        votingWeight = Math.sqrt(registration.eligibleValue * 1e18);

        assertGt(votingWeight, 0);
        assertLt(votingWeight, 2 ** 128);

        uint256 expectedRoot =
            LibPoseidon2Yul.hash_3(4, memberCommitment, votingWeight);

        uint256 zero = LibPoseidon2Yul.hash_3(6, 0, 0);

        for (uint256 i; i < 10; ++i) {
            expectedRoot = LibPoseidon2Yul.hash_3(5, expectedRoot, zero);
            zero = LibPoseidon2Yul.hash_3(5, zero, zero);
        }

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
        assertEq(governance.mainDAOMerkleLeafCount(proposalId), 1);
        assertEq(governance.getProposal(proposalId).eligibleParticipantCount, 1);
        assertEq(governance.mainDAOMerkleRoot(proposalId), expectedRoot);

        MockElectionKeyProvider provider = new MockElectionKeyProvider();

        governance.setElectionKeyProvider(address(provider));

        provider.setElectionPublicKey(
            proposalId,
            TEST_ELECTION_KEY_X,
            TEST_ELECTION_KEY_Y
        );

        governance.startMainDAVoting(proposalId);

        assertEq(
            uint256(governance.getProposal(proposalId).status),
            uint256(ProposalTypes.Status.MainDAVoting)
        );
    }

    function testExportRealGovernancePrivateVotingState() public {
        (uint256 proposalId, uint256 context,  uint256 nullifier, uint256 votingWeight) = _prepareRealPrivateVotingState();

        string memory objectKey = "privateVotingE2E";

        string memory json =
            vm.serializeUint(objectKey, "proposal_id", proposalId);

        json = vm.serializeUint(objectKey, "chain_id", block.chainid);
        json = vm.serializeAddress(
            objectKey,
            "governance_address",
            address(governance)
        );
        json = vm.serializeUint(
            objectKey,
            "merkle_root",
            governance.mainDAOMerkleRoot(proposalId)
        );
        json = vm.serializeUint(objectKey, "context", context);
        json = vm.serializeUint(objectKey, "nullifier", nullifier);
        json = vm.serializeUint(
            objectKey,
            "encryption_key_x",
            TEST_ELECTION_KEY_X
        );
        json = vm.serializeUint(
            objectKey,
            "encryption_key_y",
            TEST_ELECTION_KEY_Y
        );
        json = vm.serializeUint(objectKey, "voting_weight", votingWeight);

        vm.writeJson(json, "./circuits/e2e/dao_state.json");

        emit log_string("Exported real GovernanceCore private voting state.");
        emit log_named_uint("Proposal ID", proposalId);
        emit log_named_uint("Voting weight", votingWeight);
        emit log_named_uint("Merkle root", governance.mainDAOMerkleRoot(proposalId));
        emit log_named_uint("Member context", context);
    }

    function _loadRealGovernanceE2EProof() internal view returns (bytes memory){
        return vm.readFileBinary(
            "circuits/e2e/real_governance_e2e_proof/proof"
        );
    }

    function _loadRealGovernanceE2EInputs() internal view returns (bytes32[] memory inputs){
        bytes memory raw = vm.readFileBinary(
            "circuits/e2e/real_governance_e2e_proof/public_inputs"
        );

        assertEq(raw.length, 53 * 32);

        inputs = new bytes32[](53);

        for (uint256 i; i < 53; ++i) {
            bytes32 input;

            assembly ("memory-safe") {
                input := mload(add(add(raw, 0x20), mul(i, 0x20)))
            }

            inputs[i] = input;
        }
    }

    function _realGovernanceE2ECiphertext(bytes32[] memory inputs, uint256 offset) internal pure returns (bytes32[16] memory ciphertext) {
        for (uint256 i; i < 16; ++i) {
            ciphertext[i] = inputs[offset + i];
        }
    }

    function _assertRealGovernanceE2EInputs(uint256 proposalId, uint256 context, uint256 nullifier, bytes32[] memory inputs) internal view {
        ProposalTypes.Proposal memory proposal =
            governance.getProposal(proposalId);

        assertEq(inputs.length, 53);

        assertEq(uint256(inputs[0]), governance.mainDAOMerkleRoot(proposalId));
        assertEq(context, governance.getMainDAOMemberContext(proposalId));
        assertEq(uint256(inputs[1]), context);
        assertEq(uint256(inputs[2]), nullifier);

        assertEq(
            uint256(inputs[3]),
            proposal.mainDaoEncryptionKeyX
        );

        assertEq(
            uint256(inputs[4]),
            proposal.mainDaoEncryptionKeyY
        );

        assertEq(
            uint256(proposal.status),
            uint256(ProposalTypes.Status.MainDAVoting)
        );

        assertTrue(governance.mainDAOMerkleRootFinalized(proposalId));
    }

    function testRealGovernanceCoreAcceptsGeneratedPrivateVote() public {
        (
            uint256 proposalId,
            uint256 context,
            uint256 nullifier,

        ) = _prepareRealPrivateVotingState();

        bytes memory proof = _loadRealGovernanceE2EProof();
        bytes32[] memory inputs = _loadRealGovernanceE2EInputs();

        _assertRealGovernanceE2EInputs(
            proposalId,
            context,
            nullifier,
            inputs
        );

        HonkVerifier verifier = new HonkVerifier();

        PrivateVoting privateVoting = new PrivateVoting(
            address(governance),
            address(verifier)
        );

        vm.expectEmit(true, true, false, true, address(privateVoting));

        emit IPrivateVoting.EncryptedVoteSubmitted(
            proposalId,
            inputs[2],
            _realGovernanceE2ECiphertext(inputs, 5),
            _realGovernanceE2ECiphertext(inputs, 21),
            _realGovernanceE2ECiphertext(inputs, 37)
        );

        privateVoting.castVote(proposalId, proof, inputs);

        assertTrue(
            privateVoting.usedNullifiers(proposalId, inputs[2])
        );
    }

}
