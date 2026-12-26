
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {IParticipationSource} from "./IParticipationSource.sol";

interface IVotingPowerAdapter {
    /// @notice Returns the participation source used by this adapter.
    function source() external view returns (IParticipationSource);

    /// @notice Resolves a participant to their participation identifier.
    /// @dev Returns bytes32(0) if the participant has no participation.
    function participationIdOf(
        address participant
    ) external view returns (bytes32 participationId);

    /// @notice Creates a valuation snapshot using this adapter's source.
    /// @dev Only the configured Governance Core may call this function.
    function createValuationSnapshot()
        external
        returns (bytes32 snapshotId, uint64 valuationTimestamp);

    /// @notice Returns the eligible economic value of a participant.
    /// @dev The returned value uses 18 decimals.
    ///      For the LP adapter, 1e18 represents 1 USD.
    ///      This function does not apply the quadratic voting formula.
    function getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 valuationSnapshotId
    ) external view returns (uint256 eligibleValue);

    /// @notice Locks participation through the configured source.
    /// @dev Only the authorized Governance Core may call this.
    function lockParticipation(
        bytes32 participationId,
        uint64 lockedUntil
    ) external;
}
