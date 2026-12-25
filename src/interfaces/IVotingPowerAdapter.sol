// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {IParticipationSource} from "./IParticipationSource.sol";

interface IVotingPowerAdapter {
    /// @notice Returns the participation source used by this adapter.
    function source() external view returns (IParticipationSource);

    /// @notice Returns the eligible economic value of a participant.
    /// @dev
    /// The returned value uses 18 decimals.
    /// For the first LP adapter, 1e18 represents 1 USD.
    ///
    /// The adapter must:
    /// - verify that the participation belongs to the participant;
    /// - exclude positions that are not eligible;
    /// - apply the maturity requirements;
    /// - use the requested immutable valuation snapshot.
    ///
    /// Reverts for an invalid participation or snapshot.
    /// Returns zero if the participation has no eligible value.
    ///
    /// This is a transparent lookup API. It must not be used as the
    /// public ballot-registration mechanism for private Main DAO voting.
    function getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 valuationSnapshotId
    ) external view returns (uint256 eligibleValue);

    /// @notice Locks participation through the configured source.
    /// @dev Only the authorized Governance Core should be able to call this.
    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external;
}
