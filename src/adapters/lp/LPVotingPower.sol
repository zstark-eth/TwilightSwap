// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {IParticipationSource} from "../../interfaces/IParticipationSource.sol";
import {IVotingPowerAdapter} from "../../interfaces/IVotingPowerAdapter.sol";
import {ILPPortfolio} from "./interfaces/ILPPortfolio.sol";
import {ILPValuator} from "./interfaces/ILPValuator.sol";
import {LPPortfolioTypes} from "./LPPortfolioTypes.sol";

contract LPVotingPower is IVotingPowerAdapter {
    ILPPortfolio public immutable portfolio;
    ILPValuator public immutable valuator;

    address public immutable governanceCore;
    uint64 public immutable minPositionAge;

    error ZeroAddress();
    error InvalidContract(address target);
    error InvalidMinimumPositionAge();
    error UnauthorizedGovernance();
    error InvalidParticipationId();
    error InvalidParticipant();
    error NotPortfolioOwner(uint256 tokenId, address participant);
    error InvalidSnapshot(bytes32 snapshotId);
    error SnapshotTimestampMismatch(uint64 suppliedTimestamp, uint64 actualTimestamp);
    error ParticipationNotLocked(uint256 tokenId, uint64 lockedUntil);

    modifier onlyGovernance() {
        if (msg.sender != governanceCore) {
            revert UnauthorizedGovernance();
        }
        _;
    }

    constructor(address portfolio_, address valuator_, address governanceCore_, uint64 minPositionAge_) {
        if (portfolio_ == address(0) || valuator_ == address(0) || governanceCore_ == address(0)) {
            revert ZeroAddress();
        }

        if (portfolio_.code.length == 0) {
            revert InvalidContract(portfolio_);
        }

        if (valuator_.code.length == 0) {
            revert InvalidContract(valuator_);
        }

        if (governanceCore_.code.length == 0) {
            revert InvalidContract(governanceCore_);
        }

        if (minPositionAge_ == 0) {
            revert InvalidMinimumPositionAge();
        }

        portfolio = ILPPortfolio(portfolio_);
        valuator = ILPValuator(valuator_);
        governanceCore = governanceCore_;
        minPositionAge = minPositionAge_;
    }

    // ---------------------------------------------------------------------
    // Adapter configuration
    // ---------------------------------------------------------------------

    /// @notice Returns the participation source used by this adapter.
    function source() external view override returns (IParticipationSource) {
        return IParticipationSource(address(portfolio));
    }

    // ---------------------------------------------------------------------
    // Voting power valuation
    // ---------------------------------------------------------------------

    /// @notice Returns the total eligible economic value of a portfolio.
    /// @dev
    /// The result is denominated in USD with 18 decimals.
    /// Only positions mature at the snapshot timestamp are counted.
    /// The quadratic voting formula is intentionally not applied here.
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

        uint64 actualTimestamp = valuator.snapshotTimestamp(valuationSnapshotId);

        if (valuationTimestamp != actualTimestamp) {
            revert SnapshotTimestampMismatch(valuationTimestamp, actualTimestamp);
        }

        address currentOwner = portfolio.portfolioOwner(tokenId);

        if (currentOwner != participant) {
            revert NotPortfolioOwner(tokenId, participant);
        }

        // Governance must lock the portfolio before creating the snapshot.
        // The lock must remain active while this value is being used.
        uint64 lockedUntil = portfolio.participationLockedUntil(participationId);

        if (lockedUntil <= block.timestamp) {
            revert ParticipationNotLocked(tokenId, lockedUntil);
        }

        uint64 portfolioTransferAt = portfolio.lastTransferAt(tokenId);

        uint256 count = portfolio.positionCount(tokenId);

        for (uint256 i; i < count; ++i) {
            LPPortfolioTypes.Position memory position = portfolio.positionAt(tokenId, i);

            // Eligibility is frozen by the snapshot, not by the
            // current whitelist state.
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

            if (positionAge < minPositionAge) {
                continue;
            }

            eligibleValue += valuator.getLPValue(valuationSnapshotId, position.pool, position.lpAmount);
        }
    }

    // ---------------------------------------------------------------------
    // Participation locking
    // ---------------------------------------------------------------------

    /// @notice Locks a portfolio through the configured source.
    /// @dev Governance Core is the only authorized caller.
    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external override onlyGovernance {
        portfolio.lockParticipation(participationId, lockedUntil);
    }
}
