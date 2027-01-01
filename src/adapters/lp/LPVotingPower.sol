// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {IParticipationSource} from "../../interfaces/IParticipationSource.sol";
import {IVotingPowerAdapter} from "../../interfaces/IVotingPowerAdapter.sol";
import {ILPPortfolio} from "./interfaces/ILPPortfolio.sol";
import {ILPValuator} from "./interfaces/ILPValuator.sol";
import {LPPortfolioTypes} from "./LPPortfolioTypes.sol";

contract LPVotingPower is Ownable, IVotingPowerAdapter {
    uint256 public constant MAX_PARTICIPATION_SNAPSHOT_POSITIONS = 20;

    ILPPortfolio public immutable portfolio;
    ILPValuator public immutable valuator;

    address public governanceCore;

    struct ParticipationSnapshot {
        bytes32 participationId;
        address participant;
        bytes32 snapshotLockId;
        uint64 capturedAt;
        uint64 portfolioTransferAt;
        uint64 minimumParticipationAge;
        uint32 positionCount;
        bool exists;
        bool finalized;
        uint256 eligibleValue;
        bool aborted;
    }

    mapping(bytes32 participationSnapshotId => ParticipationSnapshot snapshot) private _participationSnapshots;

    mapping(bytes32 participationSnapshotId => LPPortfolioTypes.Position[] positions) private
        _participationSnapshotPositions;

    mapping(bytes32 snapshotLockId => bytes32 participationSnapshotId) private _participationSnapshotByLockId;

    uint256 private _participationSnapshotNonce;

    error ZeroAddress();
    error InvalidContract(address target);
    error UnauthorizedGovernance();
    error InvalidGovernanceCore();
    error GovernanceCoreAlreadySet();
    error InvalidParticipationId();
    error InvalidParticipant();
    error NotPortfolioOwner(uint256 tokenId, address participant);
    error InvalidSnapshot(bytes32 snapshotId);
    error SnapshotTimestampMismatch(uint64 suppliedTimestamp, uint64 actualTimestamp);
    error ParticipationNotLocked(uint256 tokenId, uint64 lockedUntil);
    error InvalidMinimumParticipationAge();
    error ParticipationSnapshotAlreadyAborted(bytes32 participationSnapshotId);
    error InvalidSnapshotLockId();
    error ParticipationSnapshotLockAlreadyUsed(bytes32 snapshotLockId);
    error ParticipationSnapshotNotFound(bytes32 participationSnapshotId);
    error ParticipationSnapshotAlreadyFinalized(bytes32 participationSnapshotId);
    error InvalidParticipationSnapshotPositionCount(uint256 count);
    error InvalidParticipationSnapshotPositionIndex(uint256 index);
    error ParticipationSnapshotOwnershipChanged(uint256 tokenId, address expectedOwner, address actualOwner);
    error ValuationSnapshotBeforeParticipationSnapshot(uint64 valuationTimestamp, uint64 capturedAt);
    error TimestampOverflow();

    event GovernanceCoreConfigured(address indexed governanceCore);

    event ParticipationSnapshotCreated(
        bytes32 indexed participationSnapshotId,
        bytes32 indexed participationId,
        address indexed participant,
        bytes32 snapshotLockId,
        uint64 capturedAt,
        uint32 positionCount
    );

    event ParticipationSnapshotFinalized(
        bytes32 indexed participationSnapshotId, bytes32 indexed valuationSnapshotId, uint256 eligibleValue
    );

    event ParticipationSnapshotAborted(bytes32 indexed participationSnapshotId, bytes32 indexed snapshotLockId);

    modifier onlyGovernance() {
        if (governanceCore == address(0) || msg.sender != governanceCore) {
            revert UnauthorizedGovernance();
        }
        _;
    }

    constructor(address portfolio_, address valuator_, address governanceCore_) Ownable(msg.sender) {
        if (portfolio_ == address(0) || valuator_ == address(0)) {
            revert ZeroAddress();
        }

        if (portfolio_.code.length == 0) {
            revert InvalidContract(portfolio_);
        }

        if (valuator_.code.length == 0) {
            revert InvalidContract(valuator_);
        }

        if (governanceCore_ != address(0) && governanceCore_.code.length == 0) {
            revert InvalidGovernanceCore();
        }

        portfolio = ILPPortfolio(portfolio_);
        valuator = ILPValuator(valuator_);
        governanceCore = governanceCore_;

        if (governanceCore_ != address(0)) {
            emit GovernanceCoreConfigured(governanceCore_);
        }
    }

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    /// @notice Sets Governance Core exactly once.
    /// @dev Allows deployment without a circular address dependency.
    function setGovernanceCore(address governanceCore_) external onlyOwner {
        if (governanceCore != address(0)) {
            revert GovernanceCoreAlreadySet();
        }

        if (governanceCore_ == address(0) || governanceCore_.code.length == 0) {
            revert InvalidGovernanceCore();
        }

        governanceCore = governanceCore_;

        emit GovernanceCoreConfigured(governanceCore_);
    }

    function lockConfigurationUntil(uint64 lockedUntil) external override onlyGovernance {
        portfolio.lockConfigurationUntil(lockedUntil);
        valuator.lockConfigurationUntil(lockedUntil);
    }

    // ---------------------------------------------------------------------
    // Adapter source
    // ---------------------------------------------------------------------

    function source() external view override returns (IParticipationSource) {
        return IParticipationSource(address(portfolio));
    }

    /// @notice Resolves an account to its LP Portfolio NFT identifier.
    function participationIdOf(address participant) external view override returns (bytes32 participationId) {
        if (participant == address(0)) {
            revert InvalidParticipant();
        }

        return bytes32(portfolio.portfolioOf(participant));
    }

    // ---------------------------------------------------------------------
    // Configuration and valuation snapshots
    // ---------------------------------------------------------------------

    /// @notice Captures the current whitelist and asset configuration.
    /// @dev Main DAO uses this before participant registration begins.
    function createConfigurationSnapshot() external override onlyGovernance returns (bytes32 configurationSnapshotId) {
        return valuator.createConfigurationSnapshot();
    }

    /// @notice Creates a valuation snapshot using the current configuration.
    /// @dev Retained for PreDAO and existing integrations.
    function createValuationSnapshot()
        external
        override
        onlyGovernance
        returns (bytes32 snapshotId, uint64 valuationTimestamp)
    {
        snapshotId = valuator.createSnapshot();
        valuationTimestamp = valuator.snapshotTimestamp(snapshotId);
    }

    /// @notice Creates a valuation snapshot from a frozen configuration.
    /// @dev Main DAO uses this after registration closes.
    function createValuationSnapshot(bytes32 configurationSnapshotId)
        external
        override
        onlyGovernance
        returns (bytes32 snapshotId, uint64 valuationTimestamp)
    {
        snapshotId = valuator.createSnapshot(configurationSnapshotId);
        valuationTimestamp = valuator.snapshotTimestamp(snapshotId);
    }

    // ---------------------------------------------------------------------
    // Legacy voting power valuation
    // ---------------------------------------------------------------------

    /// @notice Returns the eligible economic value of a current portfolio.
    /// @dev Used by PreDAO. Main DAO uses immutable participation snapshots.
    function getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 valuationSnapshotId,
        uint64 minimumParticipationAge
    ) external view override returns (uint256 eligibleValue) {
        uint256 tokenId = uint256(participationId);

        if (tokenId == 0) {
            revert InvalidParticipationId();
        }

        if (participant == address(0)) {
            revert InvalidParticipant();
        }

        if (minimumParticipationAge == 0) {
            revert InvalidMinimumParticipationAge();
        }

        if (!valuator.snapshotExists(valuationSnapshotId)) {
            revert InvalidSnapshot(valuationSnapshotId);
        }

        uint64 actualTimestamp = valuator.snapshotTimestamp(valuationSnapshotId);

        if (valuationTimestamp != actualTimestamp) {
            revert SnapshotTimestampMismatch(valuationTimestamp, actualTimestamp);
        }

        address currentOwner = portfolio.portfolioOwner(tokenId);

        if (currentOwner != participant) {
            revert NotPortfolioOwner(tokenId, participant);
        }

        uint64 lockedUntil = portfolio.participationLockedUntil(participationId);

        if (lockedUntil <= block.timestamp) {
            revert ParticipationNotLocked(tokenId, lockedUntil);
        }

        uint64 portfolioTransferAt = portfolio.lastTransferAt(tokenId);

        uint256 count = portfolio.positionCount(tokenId);

        for (uint256 i; i < count; ++i) {
            LPPortfolioTypes.Position memory position = portfolio.positionAt(tokenId, i);

            if (!valuator.poolIncludedInSnapshot(valuationSnapshotId, position.pool)) {
                continue;
            }

            uint64 effectiveDepositTimestamp = position.weightedDepositTimestamp;

            if (portfolioTransferAt > effectiveDepositTimestamp) {
                effectiveDepositTimestamp = portfolioTransferAt;
            }

            if (valuationTimestamp < effectiveDepositTimestamp) {
                continue;
            }

            uint256 positionAge = uint256(valuationTimestamp - effectiveDepositTimestamp);

            if (positionAge < minimumParticipationAge) {
                continue;
            }

            eligibleValue += valuator.getLPValue(valuationSnapshotId, position.pool, position.lpAmount);
        }
    }

    // ---------------------------------------------------------------------
    // Immutable participation snapshots
    // ---------------------------------------------------------------------

    /// @notice Captures a participant's LP positions and permanently locks the portfolio.
    /// @dev The lock is scoped to one proposal participation and must be released
    ///      by finalizeParticipationSnapshot after valuation.
    function createParticipationSnapshot(
        bytes32 participationId,
        address participant,
        bytes32 snapshotLockId,
        uint64 minimumParticipationAge
    ) external override onlyGovernance returns (bytes32 participationSnapshotId, uint64 capturedAt) {
        uint256 tokenId = uint256(participationId);

        if (tokenId == 0) {
            revert InvalidParticipationId();
        }

        if (participant == address(0)) {
            revert InvalidParticipant();
        }

        if (snapshotLockId == bytes32(0)) {
            revert InvalidSnapshotLockId();
        }

        if (minimumParticipationAge == 0) {
            revert InvalidMinimumParticipationAge();
        }

        if (_participationSnapshotByLockId[snapshotLockId] != bytes32(0)) {
            revert ParticipationSnapshotLockAlreadyUsed(snapshotLockId);
        }

        address currentOwner = portfolio.portfolioOwner(tokenId);

        if (currentOwner != participant || portfolio.portfolioOf(participant) != tokenId) {
            revert NotPortfolioOwner(tokenId, participant);
        }

        // Create the persistent lock before reading portfolio state.
        // Any subsequent revert rolls this lock back atomically.
        portfolio.lockParticipationForSnapshot(participationId, snapshotLockId);

        capturedAt = _toUint64(block.timestamp);

        uint64 portfolioTransferAt = portfolio.lastTransferAt(tokenId);

        uint256 positionCount = portfolio.positionCount(tokenId);

        if (positionCount > MAX_PARTICIPATION_SNAPSHOT_POSITIONS) {
            revert InvalidParticipationSnapshotPositionCount(positionCount);
        }

        uint256 nonce = ++_participationSnapshotNonce;

        participationSnapshotId =
            keccak256(abi.encode(block.chainid, address(this), nonce, participationId, snapshotLockId, capturedAt));

        _participationSnapshots[participationSnapshotId] = ParticipationSnapshot({
            participationId: participationId,
            participant: participant,
            snapshotLockId: snapshotLockId,
            capturedAt: capturedAt,
            portfolioTransferAt: portfolioTransferAt,
            minimumParticipationAge: minimumParticipationAge,
            positionCount: uint32(positionCount),
            exists: true,
            finalized: false,
            eligibleValue: 0,
            aborted: false
        });

        _participationSnapshotByLockId[snapshotLockId] = participationSnapshotId;

        for (uint256 i; i < positionCount; ++i) {
            LPPortfolioTypes.Position memory position = portfolio.positionAt(tokenId, i);

            _participationSnapshotPositions[participationSnapshotId].push(position);
        }

        emit ParticipationSnapshotCreated(
            participationSnapshotId, participationId, participant, snapshotLockId, capturedAt, uint32(positionCount)
        );
    }

    /// @notice Values a frozen participation snapshot and releases its specific portfolio lock.
    /// @dev Eligibility age is evaluated at capturedAt, not at valuation time.
    ///      The saved positions remain available after the lock is released.
    function finalizeParticipationSnapshot(bytes32 participationSnapshotId, bytes32 valuationSnapshotId)
        external
        override
        onlyGovernance
        returns (uint256 eligibleValue)
    {
        ParticipationSnapshot storage snapshot = _participationSnapshots[participationSnapshotId];

        if (!snapshot.exists) {
            revert ParticipationSnapshotNotFound(participationSnapshotId);
        }

        if (snapshot.aborted) {
            revert ParticipationSnapshotAlreadyAborted(participationSnapshotId);
        }

        if (snapshot.finalized) {
            revert ParticipationSnapshotAlreadyFinalized(participationSnapshotId);
        }

        if (!valuator.snapshotExists(valuationSnapshotId)) {
            revert InvalidSnapshot(valuationSnapshotId);
        }

        uint64 valuationTimestamp = valuator.snapshotTimestamp(valuationSnapshotId);

        if (valuationTimestamp < snapshot.capturedAt) {
            revert ValuationSnapshotBeforeParticipationSnapshot(valuationTimestamp, snapshot.capturedAt);
        }

        uint256 tokenId = uint256(snapshot.participationId);

        address currentOwner = portfolio.portfolioOwner(tokenId);

        if (currentOwner != snapshot.participant || portfolio.portfolioOf(snapshot.participant) != tokenId) {
            revert ParticipationSnapshotOwnershipChanged(tokenId, snapshot.participant, currentOwner);
        }

        LPPortfolioTypes.Position[] storage savedPositions = _participationSnapshotPositions[participationSnapshotId];

        for (uint256 i; i < savedPositions.length; ++i) {
            LPPortfolioTypes.Position storage position = savedPositions[i];

            // Transfer age applies to every position in the portfolio.
            uint64 effectiveDepositTimestamp = position.weightedDepositTimestamp;

            if (snapshot.portfolioTransferAt > effectiveDepositTimestamp) {
                effectiveDepositTimestamp = snapshot.portfolioTransferAt;
            }

            // Maturity is fixed at the participant's registration time.
            if (snapshot.capturedAt < effectiveDepositTimestamp) {
                continue;
            }

            uint256 positionAge = uint256(snapshot.capturedAt - effectiveDepositTimestamp);

            if (positionAge < snapshot.minimumParticipationAge) {
                continue;
            }

            // Pool membership is evaluated against the common valuation snapshot.
            if (!valuator.poolIncludedInSnapshot(valuationSnapshotId, position.pool)) {
                continue;
            }

            eligibleValue += valuator.getLPValue(valuationSnapshotId, position.pool, position.lpAmount);
        }

        // Release only this participation's lock. Other proposal locks remain active.
        portfolio.releaseParticipationSnapshotLock(snapshot.participationId, snapshot.snapshotLockId);

        snapshot.eligibleValue = eligibleValue;
        snapshot.finalized = true;

        emit ParticipationSnapshotFinalized(participationSnapshotId, valuationSnapshotId, eligibleValue);
    }

    /// @notice Aborts a captured participation snapshot and releases its portfolio lock.
    /// @dev No valuation is performed. The saved snapshot data remains available.
    function abortParticipationSnapshot(bytes32 participationSnapshotId) external override onlyGovernance {
        ParticipationSnapshot storage snapshot = _participationSnapshots[participationSnapshotId];

        if (!snapshot.exists) {
            revert ParticipationSnapshotNotFound(participationSnapshotId);
        }

        if (snapshot.finalized) {
            revert ParticipationSnapshotAlreadyFinalized(participationSnapshotId);
        }

        if (snapshot.aborted) {
            revert ParticipationSnapshotAlreadyAborted(participationSnapshotId);
        }

        // Release only this participation's lock.
        // Other proposals' locks on the same portfolio remain active.
        portfolio.releaseParticipationSnapshotLock(snapshot.participationId, snapshot.snapshotLockId);

        snapshot.aborted = true;

        emit ParticipationSnapshotAborted(participationSnapshotId, snapshot.snapshotLockId);
    }

    // ---------------------------------------------------------------------
    // Participation snapshot views
    // ---------------------------------------------------------------------

    function getParticipationSnapshot(bytes32 participationSnapshotId)
        external
        view
        returns (ParticipationSnapshot memory)
    {
        ParticipationSnapshot memory snapshot = _participationSnapshots[participationSnapshotId];

        if (!snapshot.exists) {
            revert ParticipationSnapshotNotFound(participationSnapshotId);
        }

        return snapshot;
    }

    function getParticipationSnapshotPosition(bytes32 participationSnapshotId, uint256 index)
        external
        view
        returns (LPPortfolioTypes.Position memory)
    {
        if (!_participationSnapshots[participationSnapshotId].exists) {
            revert ParticipationSnapshotNotFound(participationSnapshotId);
        }

        if (index >= _participationSnapshotPositions[participationSnapshotId].length) {
            revert InvalidParticipationSnapshotPositionIndex(index);
        }

        return _participationSnapshotPositions[participationSnapshotId][index];
    }

    // ---------------------------------------------------------------------
    // Participation locking
    // ---------------------------------------------------------------------

    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external override onlyGovernance {
        portfolio.lockParticipation(participationId, lockedUntil);
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _toUint64(uint256 value) internal pure returns (uint64) {
        if (value > type(uint64).max) {
            revert TimestampOverflow();
        }

        return uint64(value);
    }
}
