// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {IParticipationSource} from "../../interfaces/IParticipationSource.sol";
import {IVotingPowerAdapter} from "../../interfaces/IVotingPowerAdapter.sol";
import {ILPPortfolio} from "./interfaces/ILPPortfolio.sol";
import {ILPValuator} from "./interfaces/ILPValuator.sol";
import {LPPortfolioTypes} from "./LPPortfolioTypes.sol";

contract LPVotingPower is Ownable, IVotingPowerAdapter {
    ILPPortfolio public immutable portfolio;
    ILPValuator public immutable valuator;

    address public governanceCore;

    uint64 public immutable minPositionAge;

    error ZeroAddress();
    error InvalidContract(address target);
    error InvalidMinimumPositionAge();
    error UnauthorizedGovernance();
    error InvalidGovernanceCore();
    error GovernanceCoreAlreadySet();
    error InvalidParticipationId();
    error InvalidParticipant();
    error NotPortfolioOwner(uint256 tokenId, address participant);
    error InvalidSnapshot(bytes32 snapshotId);
    error SnapshotTimestampMismatch(
        uint64 suppliedTimestamp,
        uint64 actualTimestamp
    );
    error ParticipationNotLocked(
        uint256 tokenId,
        uint64 lockedUntil
    );

    event GovernanceCoreConfigured(address indexed governanceCore);

    modifier onlyGovernance() {
        if (
            governanceCore == address(0) ||
            msg.sender != governanceCore
        ) {
            revert UnauthorizedGovernance();
        }
        _;
    }

    constructor(
        address portfolio_,
        address valuator_,
        address governanceCore_,
        uint64 minPositionAge_
    ) Ownable(msg.sender) {
        if (
            portfolio_ == address(0) ||
            valuator_ == address(0)
        ) {
            revert ZeroAddress();
        }

        if (portfolio_.code.length == 0) {
            revert InvalidContract(portfolio_);
        }

        if (valuator_.code.length == 0) {
            revert InvalidContract(valuator_);
        }

        if (
            governanceCore_ != address(0) &&
            governanceCore_.code.length == 0
        ) {
            revert InvalidGovernanceCore();
        }

        if (minPositionAge_ == 0) {
            revert InvalidMinimumPositionAge();
        }

        portfolio = ILPPortfolio(portfolio_);
        valuator = ILPValuator(valuator_);
        governanceCore = governanceCore_;
        minPositionAge = minPositionAge_;

        if (governanceCore_ != address(0)) {
            emit GovernanceCoreConfigured(governanceCore_);
        }
    }

    // ---------------------------------------------------------------------
    // Configuration
    // ---------------------------------------------------------------------

    /// @notice Sets Governance Core exactly once.
    /// @dev Allows deployment without a circular address dependency.
    function setGovernanceCore(address governanceCore_)
        external
        onlyOwner
    {
        if (governanceCore != address(0)) {
            revert GovernanceCoreAlreadySet();
        }

        if (
            governanceCore_ == address(0) ||
            governanceCore_.code.length == 0
        ) {
            revert InvalidGovernanceCore();
        }

        governanceCore = governanceCore_;

        emit GovernanceCoreConfigured(governanceCore_);
    }

    // ---------------------------------------------------------------------
    // Adapter interface
    // ---------------------------------------------------------------------

    function source()
        external
        view
        override
        returns (IParticipationSource)
    {
        return IParticipationSource(address(portfolio));
    }

    /// @notice Resolves an account to its LP Portfolio NFT identifier.
    function participationIdOf(
        address participant
    ) external view override returns (bytes32 participationId) {
        if (participant == address(0)) {
            revert InvalidParticipant();
        }

        return bytes32(portfolio.portfolioOf(participant));
    }

    /// @notice Creates a snapshot through the LP valuation module.
    /// @dev LPValuator ownership must be transferred to this adapter.
    function createValuationSnapshot()
        external
        override
        onlyGovernance
        returns (bytes32 snapshotId, uint64 valuationTimestamp)
    {
        snapshotId = valuator.createSnapshot();
        valuationTimestamp = valuator.snapshotTimestamp(snapshotId);
    }

    // ---------------------------------------------------------------------
    // Voting power valuation
    // ---------------------------------------------------------------------

    /// @notice Returns the eligible economic value of a portfolio.
    /// @dev The result is denominated in USD with 18 decimals.
    function getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 valuationSnapshotId
    ) external view override returns (uint256 eligibleValue) {
        uint256 tokenId = uint256(participationId);

        if (tokenId == 0) {
            revert InvalidParticipationId();
        }

        if (participant == address(0)) {
            revert InvalidParticipant();
        }

        if (!valuator.snapshotExists(valuationSnapshotId)) {
            revert InvalidSnapshot(valuationSnapshotId);
        }

        uint64 actualTimestamp =
            valuator.snapshotTimestamp(valuationSnapshotId);

        if (valuationTimestamp != actualTimestamp) {
            revert SnapshotTimestampMismatch(
                valuationTimestamp,
                actualTimestamp
            );
        }

        address currentOwner = portfolio.portfolioOwner(tokenId);

        if (currentOwner != participant) {
            revert NotPortfolioOwner(tokenId, participant);
        }

        uint64 lockedUntil =
            portfolio.participationLockedUntil(participationId);

        if (lockedUntil <= block.timestamp) {
            revert ParticipationNotLocked(tokenId, lockedUntil);
        }

        uint64 portfolioTransferAt =
            portfolio.lastTransferAt(tokenId);

        uint256 count = portfolio.positionCount(tokenId);

        for (uint256 i; i < count; ++i) {
            LPPortfolioTypes.Position memory position =
                portfolio.positionAt(tokenId, i);

            if (
                !valuator.poolIncludedInSnapshot(
                    valuationSnapshotId,
                    position.pool
                )
            ) {
                continue;
            }

            uint64 effectiveDepositTimestamp =
                position.weightedDepositTimestamp;

            if (portfolioTransferAt > effectiveDepositTimestamp) {
                effectiveDepositTimestamp = portfolioTransferAt;
            }

            if (valuationTimestamp < effectiveDepositTimestamp) {
                continue;
            }

            uint256 positionAge =
                uint256(valuationTimestamp - effectiveDepositTimestamp);

            if (positionAge < minPositionAge) {
                continue;
            }

            eligibleValue += valuator.getLPValue(
                valuationSnapshotId,
                position.pool,
                position.lpAmount
            );
        }
    }

    // ---------------------------------------------------------------------
    // Participation locking
    // ---------------------------------------------------------------------

    function lockParticipation(
        bytes32 participationId,
        uint64 lockedUntil
    ) external override onlyGovernance {
        portfolio.lockParticipation(
            participationId,
            lockedUntil
        );
    }
}
