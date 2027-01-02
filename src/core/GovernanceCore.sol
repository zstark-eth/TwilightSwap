// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {LibPoseidon2Yul} from "../../lib/poseidon2-evm/src/bn254/yul/LibPoseidon2Yul.sol";

import {IncrementalMerkleTree} from "../zk/IncrementalMerkleTree.sol";

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IVotingPowerAdapter} from "../interfaces/IVotingPowerAdapter.sol";
import {IParticipationSource} from "../interfaces/IParticipationSource.sol";
import {ProposalTypes} from "./ProposalTypes.sol";
import {IElectionKeyProvider} from "../interfaces/IElectionKeyProvider.sol";

contract GovernanceCore is Ownable, ReentrancyGuard {
    using IncrementalMerkleTree for IncrementalMerkleTree.Tree;
    // Initial governance parameters.
    uint256 public minProposerValue = 5_000 ether;
    uint64 public minParticipationAge = 30 days;
    uint32 public minSupporters = 15;

    // Safety bounds for future DAO-controlled configuration.
    uint32 public constant MAX_CONFIGURABLE_SUPPORTERS = 1_000;
    uint32 public constant MAX_MAIN_DAO_PARTICIPANTS = 1_000;
    uint32 public constant MAX_FINALIZATION_BATCH_SIZE = 20;

    uint64 public constant PRE_DAO_DURATION = 1 days;
    uint64 public constant MAIN_DAO_DELAY = 3 days;
    uint64 public constant MAIN_DAO_REGISTRATION_DURATION = 1 days;
    uint64 public constant MAIN_DAO_VOTING_DURATION = 3 days;
    uint64 public constant PROPOSAL_COOLDOWN = 30 days;
    uint256 public constant BN254_FIELD_MODULUS = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;
    uint256 private constant VOTING_WEIGHT_SCALE = 1e18;

    bytes32 private constant MEMBER_CONTEXT_DOMAIN = keccak256("TWILIGHT_MAIN_DAO_MEMBER_CONTEXT_V1");

    IVotingPowerAdapter public immutable votingPowerAdapter;

    uint256 public proposalCount;
    uint256 public minimumSupporterValue;

    address public governanceExecutor;
    IElectionKeyProvider public electionKeyProvider;

    mapping(uint256 proposalId => ProposalTypes.Proposal proposal) private _proposals;

    mapping(uint256 proposalId => mapping(bytes32 participationId => bool supported)) private _hasSupported;

    mapping(
        uint256 proposalId => mapping(bytes32 participationId => ProposalTypes.MainDAORegistration registration)
    ) private _mainDAORegistrations;

    mapping(uint256 proposalId => bytes32[] participationIds) private _mainDAORegistrationParticipationIds;

    mapping(address proposer => uint64 timestamp) public lastProposalCreatedAt;
    mapping(uint256 proposalId => uint32 cursor) public mainDAORegistrationAbortCursor;
    mapping(uint256 proposalId => mapping(uint256 commitment => bool used)) private _usedMainDAOMemberCommitments;
    mapping(uint256 proposalId => IncrementalMerkleTree.Tree tree) private _mainDAOMerkleTrees;
    mapping(uint256 proposalId => uint256[11] zeroes) private _mainDAOMerkleZeroes;
    mapping(uint256 proposalId => uint256 root) public mainDAOMerkleRoot;
    mapping(uint256 proposalId => uint32 leafCount) public mainDAOMerkleLeafCount;
    mapping(uint256 proposalId => bool finalized) public mainDAOMerkleRootFinalized;

    error InvalidAdapter();
    error InvalidParticipationSource();
    error InvalidMinimumSupporterValue();
    error InvalidProposalHash();
    error NoParticipation(address participant);
    error ProposalCooldownActive(uint64 availableAt);
    error InsufficientProposerValue();
    error InsufficientSupporterValue();
    error InsufficientRegistrationValue(uint256 actualValue, uint256 requiredValue);
    error UnknownProposal(uint256 proposalId);
    error ProposalNotActive(uint256 proposalId);
    error PreDAOStillActive(uint256 proposalId, uint64 endsAt);
    error AlreadySupported(uint256 proposalId);
    error AlreadyRegisteredForMainDAO(uint256 proposalId, bytes32 participationId);
    error MainDAOStartNotReached(uint64 startsAt);
    error RegistrationNotActive(uint256 proposalId);
    error RegistrationStillActive(uint64 endsAt);
    error TimestampOverflow();
    error GovernanceExecutorAlreadySet();
    error InvalidGovernanceExecutor();
    error ElectionKeyProviderAlreadySet();
    error InvalidElectionKeyProvider();
    error ElectionKeyProviderNotConfigured();
    error ElectionKeyUnavailable(uint256 proposalId);
    error InvalidElectionPublicKey();
    error MainDAORegistrationNotFinalized(uint256 proposalId);
    error MainDAOMerkleRootNotFinalized(uint256 proposalId);
    error NoEligibleMainDAOParticipants(uint256 proposalId);
    error MainDAOMerkleLeafCountMismatch(uint256 eligibleCount, uint256 leafCount);
    error VotingNotActive(uint256 proposalId);
    error VotingStillActive(uint64 endsAt);
    error UnauthorizedGovernanceExecutor();
    error InvalidGovernanceParameters();
    error TooManyMainDAOParticipants(uint256 maximum);
    error InvalidFinalizationBatchSize(uint256 requested, uint256 maximum);
    error RegistrationFinalizationNotActive(uint256 proposalId);
    error RegistrationAbortNotActive(uint256 proposalId);
    error InvalidMemberCommitment();
    error DuplicateMemberCommitment(uint256 commitment);
    error MemberContextUnavailable(uint256 proposalId);
    error VotingWeightOverflow(uint256 eligibleValue);

    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        bytes32 indexed contentHash,
        string metadataURI,
        uint64 preDaoEndsAt,
        bytes32 proposerSnapshotId
    );

    event GovernanceParametersUpdated(
        uint256 minProposerValue, uint64 minParticipationAge, uint32 minSupporters, uint256 minimumSupporterValue
    );

    event GovernanceExecutorConfigured(address indexed executor);

    event ElectionKeyProviderConfigured(address indexed provider);

    event MainDAVotingStarted(
        uint256 indexed proposalId,
        uint256 merkleRoot,
        uint32 leafCount,
        uint256 encryptionKeyX,
        uint256 encryptionKeyY,
        uint64 votingStartedAt,
        uint64 votingEndsAt
    );

    event MainDAVotingClosed(uint256 indexed proposalId, uint64 closedAt);

    event SupportRegistered(uint256 indexed proposalId, uint32 supporterCount);

    event PreDAOFinalized(
        uint256 indexed proposalId, ProposalTypes.Status status, uint32 supporterCount, uint64 mainDaoStartsAt
    );

    event MainDAORegistrationStarted(
        uint256 indexed proposalId,
        bytes32 indexed configurationSnapshotId,
        uint64 registrationStartedAt,
        uint64 registrationEndsAt
    );

    event MainDAOParticipantRegistered(
        uint256 indexed proposalId,
        bytes32 indexed participationId,
        address indexed participant,
        bytes32 participationSnapshotId,
        uint64 registeredAt,
        uint32 registeredParticipantCount
    );

    event MainDAOValuationSnapshotCreated(
        uint256 indexed proposalId, bytes32 indexed snapshotId, uint64 snapshotTimestamp
    );

    event MainDAORegistrationClosed(uint256 indexed proposalId, uint32 registeredParticipantCount);

    event MainDAORegistrationFinalizationProgress(
        uint256 indexed proposalId,
        uint32 finalizedParticipantCount,
        uint32 registeredParticipantCount,
        uint32 eligibleParticipantCount
    );

    event MainDAORegistrationFinalized(
        uint256 indexed proposalId,
        bytes32 indexed valuationSnapshotId,
        uint32 registeredParticipantCount,
        uint32 eligibleParticipantCount
    );

    event MainDAORegistrationAbortStarted(
        uint256 indexed proposalId, uint32 registeredParticipantCount, bytes32 failureHash
    );

    event MainDAORegistrationAbortProgress(
        uint256 indexed proposalId, uint32 abortedParticipantCount, uint32 registeredParticipantCount
    );

    event MainDAORegistrationAborted(uint256 indexed proposalId, uint32 abortedParticipantCount);

    event MainDAOMerkleRootFinalized(uint256 indexed proposalId, uint256 merkleRoot, uint32 leafCount);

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
    // Access control
    // ---------------------------------------------------------------------

    modifier onlyGovernanceExecutor() {
        if (governanceExecutor == address(0) || msg.sender != governanceExecutor) {
            revert UnauthorizedGovernanceExecutor();
        }
        _;
    }

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    /// @notice Configures the DAO execution contract exactly once.
    /// @dev This is an initial deployment operation controlled by the owner.
    function setGovernanceExecutor(address executor) external onlyOwner {
        if (governanceExecutor != address(0)) {
            revert GovernanceExecutorAlreadySet();
        }

        if (executor == address(0) || executor.code.length == 0) {
            revert InvalidGovernanceExecutor();
        }

        governanceExecutor = executor;

        emit GovernanceExecutorConfigured(executor);
    }

    /// @notice Configures the election key provider exactly once.
    /// @dev The provider must supply a public key for each proposal.
    function setElectionKeyProvider(address provider) external onlyOwner {
        if (address(electionKeyProvider) != address(0)) {
            revert ElectionKeyProviderAlreadySet();
        }

        if (provider == address(0) || provider.code.length == 0) {
            revert InvalidElectionKeyProvider();
        }

        electionKeyProvider = IElectionKeyProvider(provider);

        emit ElectionKeyProviderConfigured(provider);
    }

    /// @notice Updates governance parameters through approved DAO execution.
    /// @dev Only the configured execution contract may call this function.
    function updateGovernanceParameters(
        uint256 newMinProposerValue,
        uint64 newMinParticipationAge,
        uint32 newMinSupporters,
        uint256 newMinimumSupporterValue
    ) external onlyGovernanceExecutor {
        if (
            newMinProposerValue == 0 || newMinParticipationAge == 0 || newMinSupporters == 0
                || newMinSupporters > MAX_CONFIGURABLE_SUPPORTERS || newMinimumSupporterValue == 0
        ) {
            revert InvalidGovernanceParameters();
        }

        minProposerValue = newMinProposerValue;
        minParticipationAge = newMinParticipationAge;
        minSupporters = newMinSupporters;
        minimumSupporterValue = newMinimumSupporterValue;

        emit GovernanceParametersUpdated(
            newMinProposerValue, newMinParticipationAge, newMinSupporters, newMinimumSupporterValue
        );
    }

    // ---------------------------------------------------------------------
    // Proposal creation
    // ---------------------------------------------------------------------

    /// @notice Creates a proposal and starts its PreDAO phase.
    /// @dev The proposer must satisfy the current frozen requirements.
    function createProposal(bytes32 contentHash, string calldata metadataURI)
        external
        nonReentrant
        returns (uint256 proposalId)
    {
        if (contentHash == bytes32(0)) {
            revert InvalidProposalHash();
        }

        _checkProposalCooldown(msg.sender);

        // Freeze current governance parameters for this proposal.
        uint256 proposerValueRequirement = minProposerValue;
        uint64 proposalAgeRequirement = minParticipationAge;
        uint32 proposalSupporterRequirement = minSupporters;
        uint256 supporterValueRequirement = minimumSupporterValue;

        uint64 createdAt = _toUint64(block.timestamp);
        uint64 preDaoEndsAt = _toUint64(block.timestamp + PRE_DAO_DURATION);

        // Freeze LP pool whitelist and valuation configuration during PreDAO.
        votingPowerAdapter.lockConfigurationUntil(preDaoEndsAt);

        bytes32 snapshotId;
        uint64 snapshotTimestamp;
        uint256 eligibleValue;

        (, snapshotId, snapshotTimestamp, eligibleValue) =
            _lockAndValue(msg.sender, preDaoEndsAt, proposalAgeRequirement);

        if (eligibleValue < proposerValueRequirement) {
            revert InsufficientProposerValue();
        }

        proposalId = ++proposalCount;

        _proposals[proposalId] = ProposalTypes.Proposal({
            proposer: msg.sender,
            contentHash: contentHash,
            metadataURI: metadataURI,
            proposerSnapshotId: snapshotId,
            proposerSnapshotTimestamp: snapshotTimestamp,
            mainDaoConfigurationSnapshotId: bytes32(0),
            mainDaoSnapshotId: bytes32(0),
            mainDaoSnapshotTimestamp: 0,
            createdAt: createdAt,
            preDaoEndsAt: preDaoEndsAt,
            mainDaoStartsAt: 0,
            mainDaoRegistrationStartedAt: 0,
            mainDaoRegistrationEndsAt: 0,
            minimumProposerValue: proposerValueRequirement,
            minimumParticipationAge: proposalAgeRequirement,
            requiredSupporters: proposalSupporterRequirement,
            minimumSupporterValue: supporterValueRequirement,
            supporterCount: 0,
            registeredParticipantCount: 0,
            finalizedParticipantCount: 0,
            eligibleParticipantCount: 0,
            finalizationCursor: 0,
            status: ProposalTypes.Status.PreDAO,
            mainDaoEncryptionKeyX: 0,
            mainDaoEncryptionKeyY: 0,
            mainDaoVotingStartedAt: 0,
            mainDaoVotingEndsAt: 0
        });

        lastProposalCreatedAt[msg.sender] = createdAt;

        emit ProposalCreated(proposalId, msg.sender, contentHash, metadataURI, preDaoEndsAt, snapshotId);
    }

    // ---------------------------------------------------------------------
    // PreDAO support
    // ---------------------------------------------------------------------

    /// @notice Registers the caller's support for an active PreDAO proposal.
    /// @dev A participation can support each proposal only once.
    function supportProposal(uint256 proposalId) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getActivePreDAO(proposalId);

        bytes32 participationId = votingPowerAdapter.participationIdOf(msg.sender);

        if (participationId == bytes32(0)) {
            revert NoParticipation(msg.sender);
        }

        if (_hasSupported[proposalId][participationId]) {
            revert AlreadySupported(proposalId);
        }

        (,,, uint256 eligibleValue) = _lockAndValue(msg.sender, proposal.preDaoEndsAt, proposal.minimumParticipationAge);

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
    /// @dev Anyone may call this function after the deadline.
    function finalizePreDAO(uint256 proposalId) external {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.PreDAO) {
            revert ProposalNotActive(proposalId);
        }

        if (block.timestamp < proposal.preDaoEndsAt) {
            revert PreDAOStillActive(proposalId, proposal.preDaoEndsAt);
        }

        if (proposal.supporterCount >= proposal.requiredSupporters) {
            proposal.status = ProposalTypes.Status.PreDAOPassed;

            // The Main DAO delay starts from the actual successful finalization.
            proposal.mainDaoStartsAt = _toUint64(block.timestamp + MAIN_DAO_DELAY);
        } else {
            proposal.status = ProposalTypes.Status.PreDAOFailed;
        }

        emit PreDAOFinalized(proposalId, proposal.status, proposal.supporterCount, proposal.mainDaoStartsAt);
    }

    // ---------------------------------------------------------------------
    // Main DAO registration
    // ---------------------------------------------------------------------

    /// @notice Opens Main DAO registration and freezes pool/feed configuration.
    /// @dev The valuation snapshot is intentionally deferred until registration closes.
    function startMainDAORegistration(uint256 proposalId) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.PreDAOPassed) {
            revert ProposalNotActive(proposalId);
        }

        if (block.timestamp < proposal.mainDaoStartsAt) {
            revert MainDAOStartNotReached(proposal.mainDaoStartsAt);
        }

        bytes32 configurationSnapshotId = votingPowerAdapter.createConfigurationSnapshot();
        _initializeMainDAOMerkleTree(proposalId);

        uint64 registrationStartedAt = _toUint64(block.timestamp);
        uint64 registrationEndsAt = _toUint64(block.timestamp + MAIN_DAO_REGISTRATION_DURATION);

        proposal.mainDaoConfigurationSnapshotId = configurationSnapshotId;
        proposal.mainDaoSnapshotId = bytes32(0);
        proposal.mainDaoSnapshotTimestamp = 0;
        proposal.mainDaoRegistrationStartedAt = registrationStartedAt;
        proposal.mainDaoRegistrationEndsAt = registrationEndsAt;
        proposal.status = ProposalTypes.Status.MainDAORegistration;

        emit MainDAORegistrationStarted(proposalId, configurationSnapshotId, registrationStartedAt, registrationEndsAt);
    }

    /// @notice Registers the caller and captures an immutable LP portfolio snapshot.
    /// @dev Economic eligibility is evaluated only after registration closes.
    function registerForMainDAO(uint256 proposalId, uint256 memberCommitment) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (
            proposal.status != ProposalTypes.Status.MainDAORegistration
                || block.timestamp >= proposal.mainDaoRegistrationEndsAt
        ) {
            revert RegistrationNotActive(proposalId);
        }

        if (proposal.registeredParticipantCount >= MAX_MAIN_DAO_PARTICIPANTS) {
            revert TooManyMainDAOParticipants(MAX_MAIN_DAO_PARTICIPANTS);
        }

        if (memberCommitment == 0 || memberCommitment >= BN254_FIELD_MODULUS) {
            revert InvalidMemberCommitment();
        }

        bytes32 participationId = votingPowerAdapter.participationIdOf(msg.sender);

        if (participationId == bytes32(0)) {
            revert NoParticipation(msg.sender);
        }

        ProposalTypes.MainDAORegistration storage registration = _mainDAORegistrations[proposalId][participationId];

        if (registration.registered) {
            revert AlreadyRegisteredForMainDAO(proposalId, participationId);
        }

        if (_usedMainDAOMemberCommitments[proposalId][memberCommitment]) {
            revert DuplicateMemberCommitment(memberCommitment);
        }

        // Every Proposal gets an independent permanent lock for this portfolio.
        bytes32 snapshotLockId = keccak256(
            abi.encode(
                keccak256("TWILIGHT_MAIN_DAO_PARTICIPATION"), address(this), block.chainid, proposalId, participationId
            )
        );

        (bytes32 participationSnapshotId, uint64 capturedAt) = votingPowerAdapter.createParticipationSnapshot(
            participationId, msg.sender, snapshotLockId, proposal.minimumParticipationAge
        );

        registration.memberCommitment = memberCommitment;
        _usedMainDAOMemberCommitments[proposalId][memberCommitment] = true;

        registration.participant = msg.sender;
        registration.participationSnapshotId = participationSnapshotId;
        registration.eligibleValue = 0;
        registration.registeredAt = capturedAt;
        registration.registered = true;
        registration.finalized = false;
        registration.eligible = false;
        registration.aborted = false;

        _mainDAORegistrationParticipationIds[proposalId].push(participationId);

        proposal.registeredParticipantCount += 1;

        emit MainDAOParticipantRegistered(
            proposalId,
            participationId,
            msg.sender,
            participationSnapshotId,
            capturedAt,
            proposal.registeredParticipantCount
        );
    }

    /// @notice Closes registration and creates one common valuation snapshot.
    /// @dev Uses the frozen configuration captured when registration started.
    function closeMainDAORegistration(uint256 proposalId) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.MainDAORegistration) {
            revert ProposalNotActive(proposalId);
        }

        if (block.timestamp < proposal.mainDaoRegistrationEndsAt) {
            revert RegistrationStillActive(proposal.mainDaoRegistrationEndsAt);
        }

        (bytes32 valuationSnapshotId, uint64 valuationTimestamp) =
            votingPowerAdapter.createValuationSnapshot(proposal.mainDaoConfigurationSnapshotId);

        _completeMainDAORegistrationClose(proposalId, proposal, valuationSnapshotId, valuationTimestamp);
    }

    /// @notice Attempts normal registration closure and starts abort only if valuation fails.
    /// @dev If the oracle is healthy, this function closes registration normally.
    ///      If valuation reverts, the proposal enters the aborting phase.
    function beginMainDAORegistrationAbort(uint256 proposalId) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.MainDAORegistration) {
            revert ProposalNotActive(proposalId);
        }

        if (block.timestamp < proposal.mainDaoRegistrationEndsAt) {
            revert RegistrationStillActive(proposal.mainDaoRegistrationEndsAt);
        }

        try votingPowerAdapter.createValuationSnapshot(proposal.mainDaoConfigurationSnapshotId) returns (
            bytes32 valuationSnapshotId, uint64 valuationTimestamp
        ) {
            // Snapshot succeeded: registration closes normally.
            // The caller cannot cancel a healthy registration through this route.
            _completeMainDAORegistrationClose(proposalId, proposal, valuationSnapshotId, valuationTimestamp);
        } catch (bytes memory reason) {
            // Snapshot failed: no valuation snapshot was created.
            // Move to a separate phase where all participant locks can be released.
            proposal.status = ProposalTypes.Status.MainDAORegistrationAborting;

            emit MainDAORegistrationAbortStarted(proposalId, proposal.registeredParticipantCount, keccak256(reason));

            // No participants means there are no locks to release.
            if (proposal.registeredParticipantCount == 0) {
                proposal.status = ProposalTypes.Status.MainDAORegistrationAborted;

                emit MainDAORegistrationAborted(proposalId, 0);
            }
        }
    }

    /// @notice Releases participant snapshot locks in bounded batches after valuation failure.
    /// @dev Anyone may process the next batch. Each lock is released exactly once.
    function abortMainDAORegistrationBatch(uint256 proposalId, uint32 maxParticipants) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.MainDAORegistrationAborting) {
            revert RegistrationAbortNotActive(proposalId);
        }

        if (maxParticipants == 0 || maxParticipants > MAX_FINALIZATION_BATCH_SIZE) {
            revert InvalidFinalizationBatchSize(maxParticipants, MAX_FINALIZATION_BATCH_SIZE);
        }

        uint256 totalParticipants = proposal.registeredParticipantCount;
        uint256 startIndex = mainDAORegistrationAbortCursor[proposalId];
        uint256 endIndex = startIndex + maxParticipants;

        if (endIndex > totalParticipants) {
            endIndex = totalParticipants;
        }

        for (uint256 i = startIndex; i < endIndex; ++i) {
            bytes32 participationId = _mainDAORegistrationParticipationIds[proposalId][i];

            ProposalTypes.MainDAORegistration storage registration = _mainDAORegistrations[proposalId][participationId];

            if (!registration.registered || registration.finalized || registration.aborted) {
                revert RegistrationAbortNotActive(proposalId);
            }

            votingPowerAdapter.abortParticipationSnapshot(registration.participationSnapshotId);

            registration.aborted = true;
        }

        mainDAORegistrationAbortCursor[proposalId] = uint32(endIndex);

        emit MainDAORegistrationAbortProgress(proposalId, uint32(endIndex), uint32(totalParticipants));

        if (endIndex == totalParticipants) {
            proposal.status = ProposalTypes.Status.MainDAORegistrationAborted;

            emit MainDAORegistrationAborted(proposalId, uint32(endIndex));
        }
    }

    /// @notice Finalizes a bounded batch of registered participants.
    /// @dev Anyone may process the next batch. Each participant's snapshot lock
    ///      is released only after its economic value has been evaluated.
    function finalizeMainDAORegistration(uint256 proposalId, uint32 maxParticipants) external nonReentrant {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (
            proposal.status != ProposalTypes.Status.MainDAORegistrationClosed
                && proposal.status != ProposalTypes.Status.MainDAORegistrationFinalizing
        ) {
            revert RegistrationFinalizationNotActive(proposalId);
        }

        if (maxParticipants == 0 || maxParticipants > MAX_FINALIZATION_BATCH_SIZE) {
            revert InvalidFinalizationBatchSize(maxParticipants, MAX_FINALIZATION_BATCH_SIZE);
        }

        uint256 totalParticipants = proposal.registeredParticipantCount;
        uint256 startIndex = proposal.finalizationCursor;
        uint256 endIndex = startIndex + maxParticipants;

        if (endIndex > totalParticipants) {
            endIndex = totalParticipants;
        }

        proposal.status = ProposalTypes.Status.MainDAORegistrationFinalizing;

        for (uint256 i = startIndex; i < endIndex; ++i) {
            bytes32 participationId = _mainDAORegistrationParticipationIds[proposalId][i];

            ProposalTypes.MainDAORegistration storage registration = _mainDAORegistrations[proposalId][participationId];

            if (!registration.registered || registration.finalized) {
                revert RegistrationFinalizationNotActive(proposalId);
            }

            uint256 eligibleValue = votingPowerAdapter.finalizeParticipationSnapshot(
                registration.participationSnapshotId, proposal.mainDaoSnapshotId
            );

            registration.eligibleValue = eligibleValue;
            registration.finalized = true;
            registration.eligible = eligibleValue >= proposal.minimumSupporterValue;

            proposal.finalizedParticipantCount += 1;

            if (registration.eligible) {
                proposal.eligibleParticipantCount += 1;

                _appendMainDAOMember(proposalId, registration.memberCommitment, eligibleValue);
            }
        }

        proposal.finalizationCursor = uint32(endIndex);

        emit MainDAORegistrationFinalizationProgress(
            proposalId,
            proposal.finalizedParticipantCount,
            proposal.registeredParticipantCount,
            proposal.eligibleParticipantCount
        );

        if (endIndex == totalParticipants) {
            _finalizeMainDAOMerkleTree(proposalId);
            proposal.status = ProposalTypes.Status.MainDAORegistrationFinalized;

            emit MainDAORegistrationFinalized(
                proposalId,
                proposal.mainDaoSnapshotId,
                proposal.registeredParticipantCount,
                proposal.eligibleParticipantCount
            );
        }
    }

    // ---------------------------------------------------------------------
    // Main DAO private voting lifecycle
    // ---------------------------------------------------------------------

    /// @notice Starts private voting after registration and Merkle finalization.
    /// @dev Anyone may start voting once an election key is available.
    function startMainDAVoting(uint256 proposalId) external {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.MainDAORegistrationFinalized) {
            revert MainDAORegistrationNotFinalized(proposalId);
        }

        if (!mainDAOMerkleRootFinalized[proposalId]) {
            revert MainDAOMerkleRootNotFinalized(proposalId);
        }

        uint32 leafCount = mainDAOMerkleLeafCount[proposalId];

        if (proposal.eligibleParticipantCount == 0 || leafCount == 0) {
            revert NoEligibleMainDAOParticipants(proposalId);
        }

        if (leafCount != proposal.eligibleParticipantCount) {
            revert MainDAOMerkleLeafCountMismatch(
                proposal.eligibleParticipantCount,
                leafCount
            );
        }

        IElectionKeyProvider provider = electionKeyProvider;

        if (address(provider) == address(0)) {
            revert ElectionKeyProviderNotConfigured();
        }

        (uint256 publicKeyX, uint256 publicKeyY, bool available) =
            provider.getElectionPublicKey(proposalId);

        if (!available) {
            revert ElectionKeyUnavailable(proposalId);
        }

        if (
            (publicKeyX == 0 && publicKeyY == 0)
                || publicKeyX >= BN254_FIELD_MODULUS
                || publicKeyY >= BN254_FIELD_MODULUS
        ) {
            revert InvalidElectionPublicKey();
        }

        uint64 votingStartedAt = _toUint64(block.timestamp);
        uint64 votingEndsAt = _toUint64(
            block.timestamp + MAIN_DAO_VOTING_DURATION
        );

        proposal.mainDaoEncryptionKeyX = publicKeyX;
        proposal.mainDaoEncryptionKeyY = publicKeyY;
        proposal.mainDaoVotingStartedAt = votingStartedAt;
        proposal.mainDaoVotingEndsAt = votingEndsAt;
        proposal.status = ProposalTypes.Status.MainDAVoting;

        emit MainDAVotingStarted(
            proposalId,
            mainDAOMerkleRoot[proposalId],
            leafCount,
            publicKeyX,
            publicKeyY,
            votingStartedAt,
            votingEndsAt
        );
    }

    /// @notice Closes Main DAO voting after its deadline.
    /// @dev Anyone may close voting after the deadline.
    function closeMainDAVoting(uint256 proposalId) external {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.status != ProposalTypes.Status.MainDAVoting) {
            revert VotingNotActive(proposalId);
        }

        if (block.timestamp < proposal.mainDaoVotingEndsAt) {
            revert VotingStillActive(proposal.mainDaoVotingEndsAt);
        }

        proposal.status = ProposalTypes.Status.MainDAVotingClosed;

        emit MainDAVotingClosed(proposalId, _toUint64(block.timestamp));
    }

    function _completeMainDAORegistrationClose(
        uint256 proposalId,
        ProposalTypes.Proposal storage proposal,
        bytes32 valuationSnapshotId,
        uint64 valuationTimestamp
    ) internal {
        proposal.mainDaoSnapshotId = valuationSnapshotId;
        proposal.mainDaoSnapshotTimestamp = valuationTimestamp;
        proposal.status = ProposalTypes.Status.MainDAORegistrationClosed;

        emit MainDAOValuationSnapshotCreated(proposalId, valuationSnapshotId, valuationTimestamp);

        emit MainDAORegistrationClosed(proposalId, proposal.registeredParticipantCount);

        // An empty registration has nothing to finalize.
        if (proposal.registeredParticipantCount == 0) {
            _finalizeMainDAOMerkleTree(proposalId);
            proposal.status = ProposalTypes.Status.MainDAORegistrationFinalized;
            emit MainDAORegistrationFinalized(proposalId, valuationSnapshotId, 0, 0);
        }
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

    function hasRegisteredForMainDAO(uint256 proposalId, bytes32 participationId) external view returns (bool) {
        _getProposalStorage(proposalId);
        return _mainDAORegistrations[proposalId][participationId].registered;
    }

    function getMainDAORegistration(uint256 proposalId, bytes32 participationId)
        external
        view
        returns (ProposalTypes.MainDAORegistration memory)
    {
        _getProposalStorage(proposalId);
        return _mainDAORegistrations[proposalId][participationId];
    }

    /// @notice Returns all registered participation IDs in registration order.
    /// @dev Includes participants who will later fail the economic eligibility threshold.
    function getMainDAORegistrationParticipationIds(uint256 proposalId) external view returns (bytes32[] memory) {
        _getProposalStorage(proposalId);

        return _mainDAORegistrationParticipationIds[proposalId];
    }

    /// @notice Returns the proposal-specific context used for member commitments.
    /// @dev The context is available after Main DAO registration starts.
    function getMainDAOMemberContext(uint256 proposalId) external view returns (uint256) {
        ProposalTypes.Proposal storage proposal = _getProposalStorage(proposalId);

        if (proposal.mainDaoConfigurationSnapshotId == bytes32(0)) {
            revert MemberContextUnavailable(proposalId);
        }

        return uint256(
            keccak256(
            abi.encode(
            MEMBER_CONTEXT_DOMAIN, block.chainid, address(this), proposalId, proposal.mainDaoConfigurationSnapshotId
        )
        )
        ) % BN254_FIELD_MODULUS;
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
    ///      the participant using that snapshot and the supplied age limit.
    function _lockAndValue(address participant, uint64 lockedUntil, uint64 minimumParticipationAge)
        internal
        returns (bytes32 participationId, bytes32 snapshotId, uint64 snapshotTimestamp, uint256 eligibleValue)
    {
        participationId = votingPowerAdapter.participationIdOf(participant);

        if (participationId == bytes32(0)) {
            revert NoParticipation(participant);
        }

        votingPowerAdapter.lockParticipation(participationId, lockedUntil);

        (snapshotId, snapshotTimestamp) = votingPowerAdapter.createValuationSnapshot();

        eligibleValue = votingPowerAdapter.getEligibleValue(
            participationId, participant, snapshotTimestamp, snapshotId, minimumParticipationAge
        );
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

    function _initializeMainDAOMerkleTree(uint256 proposalId) internal {
        uint256[11] memory zeroes = IncrementalMerkleTree.computeZeroes();

        for (uint256 i; i <= 10; ++i) {
            _mainDAOMerkleZeroes[proposalId][i] = zeroes[i];
        }

        _mainDAOMerkleTrees[proposalId].initialize(zeroes[10]);
    }

    function _appendMainDAOMember(uint256 proposalId, uint256 memberCommitment, uint256 eligibleValue) internal {
        if (eligibleValue > type(uint256).max / VOTING_WEIGHT_SCALE) {
            revert VotingWeightOverflow(eligibleValue);
        }

        // eligibleValue has 18 USD decimals.
        // Multiplying by 1e18 gives an 18-decimal fixed-point square root.
        uint256 votingWeight = Math.sqrt(eligibleValue * VOTING_WEIGHT_SCALE);

        uint256 leaf = LibPoseidon2Yul.hash_3(4, memberCommitment, votingWeight);

        _mainDAOMerkleTrees[proposalId].insert(leaf, _mainDAOMerkleZeroes[proposalId]);
    }

    function _finalizeMainDAOMerkleTree(uint256 proposalId) internal {
        (uint256 finalRoot, uint32 leafCount) = _mainDAOMerkleTrees[proposalId].finalize();

        mainDAOMerkleRoot[proposalId] = finalRoot;
        mainDAOMerkleLeafCount[proposalId] = leafCount;
        mainDAOMerkleRootFinalized[proposalId] = true;

        emit MainDAOMerkleRootFinalized(proposalId, finalRoot, leafCount);
    }
}
