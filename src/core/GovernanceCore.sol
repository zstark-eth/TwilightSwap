// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IVotingPowerAdapter} from "../interfaces/IVotingPowerAdapter.sol";
import {IParticipationSource} from "../interfaces/IParticipationSource.sol";
import {ProposalTypes} from "./ProposalTypes.sol";

contract GovernanceCore is Ownable, ReentrancyGuard {
    uint256 public constant MIN_PROPOSER_VALUE = 10_000 ether;

    uint32 public constant MIN_SUPPORTERS = 20;

    uint64 public constant PRE_DAO_DURATION = 1 days;
    uint64 public constant MAIN_DAO_DELAY = 3 days;
    uint64 public constant PROPOSAL_COOLDOWN = 30 days;

    IVotingPowerAdapter public immutable votingPowerAdapter;

    uint256 public proposalCount;

    /// @notice Minimum economic value required from a PreDAO supporter.
    /// @dev The value is copied into every new proposal.
    uint256 public minimumSupporterValue;

    mapping(uint256 proposalId => ProposalTypes.Proposal proposal) private _proposals;

    mapping(uint256 proposalId => mapping(bytes32 participationId => bool supported)) private _hasSupported;

    mapping(address proposer => uint64 timestamp) public lastProposalCreatedAt;

    error InvalidAdapter();
    error InvalidParticipationSource();
    error InvalidMinimumSupporterValue();
    error InvalidProposalHash();
    error NoParticipation(address participant);
    error ProposalCooldownActive(uint64 availableAt);
    error InsufficientProposerValue();
    error InsufficientSupporterValue();
    error UnknownProposal(uint256 proposalId);
    error ProposalNotActive(uint256 proposalId);
    error PreDAOStillActive(uint256 proposalId, uint64 endsAt);
    error AlreadySupported(uint256 proposalId);
    error TimestampOverflow();

    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        bytes32 indexed contentHash,
        string metadataURI,
        uint64 preDaoEndsAt,
        bytes32 proposerSnapshotId
    );

    /// @notice Emits the new aggregate count without exposing a stored
    ///         supporter address or portfolio identifier in the event.
    event SupportRegistered(uint256 indexed proposalId, uint32 supporterCount);

    event PreDAOFinalized(
        uint256 indexed proposalId, ProposalTypes.Status status, uint32 supporterCount, uint64 mainDaoStartsAt
    );

    event MinimumSupporterValueUpdated(uint256 oldValue, uint256 newValue);

    constructor(address votingPowerAdapter_, uint256 initialMinimumSupporterValue_) Ownable(msg.sender) {
        if (votingPowerAdapter_ == address(0) || votingPowerAdapter_.code.length == 0) {
            revert InvalidAdapter();
        }

        if (initialMinimumSupporterValue_ == 0) {
            revert InvalidMinimumSupporterValue();
        }

        IVotingPowerAdapter adapter_ = IVotingPowerAdapter(votingPowerAdapter_);

        IParticipationSource source_ = adapter_.source();

        if (address(source_) == address(0) || address(source_).code.length == 0) {
            revert InvalidParticipationSource();
        }

        votingPowerAdapter = adapter_;
        minimumSupporterValue = initialMinimumSupporterValue_;
    }

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    /// @notice Sets the minimum value required from future PreDAO supporters.
    /// @dev Existing proposals retain their original threshold.
    function setMinimumSupporterValue(uint256 newMinimum) external onlyOwner {
        if (newMinimum == 0) {
            revert InvalidMinimumSupporterValue();
        }

        uint256 oldMinimum = minimumSupporterValue;

        minimumSupporterValue = newMinimum;

        emit MinimumSupporterValueUpdated(oldMinimum, newMinimum);
    }

    // ---------------------------------------------------------------------
    // Proposal creation
    // ---------------------------------------------------------------------

    /// @notice Creates a proposal and starts its PreDAO phase.
    /// @dev The proposer must hold mature participation worth at least $10,000.
    function createProposal(bytes32 contentHash, string calldata metadataURI)
        external
        nonReentrant
        returns (uint256 proposalId)
    {
        if (contentHash == bytes32(0)) {
            revert InvalidProposalHash();
        }

        _checkProposalCooldown(msg.sender);

        uint64 createdAt = _toUint64(block.timestamp);

        uint64 preDaoEndsAt = _toUint64(block.timestamp + PRE_DAO_DURATION);

        (bytes32 participationId, bytes32 snapshotId, uint64 snapshotTimestamp, uint256 eligibleValue) =
            _lockAndValue(msg.sender, preDaoEndsAt);

        if (participationId == bytes32(0)) {
            revert NoParticipation(msg.sender);
        }

        if (eligibleValue < MIN_PROPOSER_VALUE) {
            revert InsufficientProposerValue();
        }

        proposalId = ++proposalCount;

        _proposals[proposalId] = ProposalTypes.Proposal({
            proposer: msg.sender,
            contentHash: contentHash,
            metadataURI: metadataURI,
            proposerSnapshotId: snapshotId,
            proposerSnapshotTimestamp: snapshotTimestamp,
            createdAt: createdAt,
            preDaoEndsAt: preDaoEndsAt,
            mainDaoStartsAt: 0,
            supporterCount: 0,
            minimumSupporterValue: minimumSupporterValue,
            status: ProposalTypes.Status.PreDAO
        });

        lastProposalCreatedAt[msg.sender] = createdAt;

        emit ProposalCreated(proposalId, msg.sender, contentHash, metadataURI, preDaoEndsAt, snapshotId);
    }

    // ---------------------------------------------------------------------
    // PreDAO support
    // ---------------------------------------------------------------------

    /// @notice Registers the caller's support for an active PreDAO proposal.
    /// @dev Each participation can support a proposal only once.
    ///      The portfolio is locked before its individual valuation snapshot.
    function supportProposal(uint256 proposalId) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getActivePreDAO(proposalId);

        bytes32 participationId = votingPowerAdapter.participationIdOf(msg.sender);

        if (participationId == bytes32(0)) {
            revert NoParticipation(msg.sender);
        }

        if (_hasSupported[proposalId][participationId]) {
            revert AlreadySupported(proposalId);
        }

        (,,, uint256 eligibleValue) = _lockAndValue(msg.sender, proposal.preDaoEndsAt);

        if (eligibleValue < proposal.minimumSupporterValue) {
            revert InsufficientSupporterValue();
        }

        _hasSupported[proposalId][participationId] = true;

        proposal.supporterCount += 1;

        emit SupportRegistered(proposalId, proposal.supporterCount);
    }

    // ---------------------------------------------------------------------
    // PreDAO finalization
    // ---------------------------------------------------------------------

    /// @notice Finalizes an ended PreDAO.
    /// @dev Anyone may call this function after the PreDAO deadline.
    function finalizePreDAO(uint256 proposalId) external {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.PreDAO) {
            revert ProposalNotActive(proposalId);
        }

        if (block.timestamp < proposal.preDaoEndsAt) {
            revert PreDAOStillActive(proposalId, proposal.preDaoEndsAt);
        }

        if (proposal.supporterCount >= MIN_SUPPORTERS) {
            proposal.status = ProposalTypes.Status.PreDAOPassed;

            proposal.mainDaoStartsAt = _toUint64(uint256(proposal.preDaoEndsAt) + MAIN_DAO_DELAY);
        } else {
            proposal.status = ProposalTypes.Status.PreDAOFailed;
        }

        emit PreDAOFinalized(proposalId, proposal.status, proposal.supporterCount, proposal.mainDaoStartsAt);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    function getProposal(uint256 proposalId) external view returns (ProposalTypes.Proposal memory) {
        return _getProposalStorage(proposalId);
    }

    function hasSupported(uint256 proposalId, bytes32 participationId) external view returns (bool) {
        return _hasSupported[proposalId][participationId];
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _checkProposalCooldown(address proposer) internal view {
        uint64 lastCreatedAt = lastProposalCreatedAt[proposer];

        if (lastCreatedAt == 0) {
            return;
        }

        uint64 availableAt = _toUint64(uint256(lastCreatedAt) + PROPOSAL_COOLDOWN);

        if (block.timestamp < availableAt) {
            revert ProposalCooldownActive(availableAt);
        }
    }

    /// @dev Locks participation, creates a valuation snapshot and evaluates
    ///      the participant using that snapshot.
    function _lockAndValue(address participant, uint64 lockedUntil)
        internal
        returns (bytes32 participationId, bytes32 snapshotId, uint64 snapshotTimestamp, uint256 eligibleValue)
    {
        participationId = votingPowerAdapter.participationIdOf(participant);

        if (participationId == bytes32(0)) {
            revert NoParticipation(participant);
        }

        votingPowerAdapter.lockParticipation(participationId, lockedUntil);

        (snapshotId, snapshotTimestamp) = votingPowerAdapter.createValuationSnapshot();

        eligibleValue = votingPowerAdapter.getEligibleValue(participationId, participant, snapshotTimestamp, snapshotId);
    }

    function _getActivePreDAO(uint256 proposalId) internal view returns (ProposalTypes.Proposal storage proposal) {
        proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.PreDAO || block.timestamp >= proposal.preDaoEndsAt) {
            revert ProposalNotActive(proposalId);
        }
    }

    function _getProposalStorage(uint256 proposalId) internal view returns (ProposalTypes.Proposal storage proposal) {
        proposal = _proposals[proposalId];

        if (proposal.status == ProposalTypes.Status.None) {
            revert UnknownProposal(proposalId);
        }
    }

    function _toUint64(uint256 value) internal pure returns (uint64) {
        if (value > type(uint64).max) {
            revert TimestampOverflow();
        }

        return uint64(value);
    }
}
