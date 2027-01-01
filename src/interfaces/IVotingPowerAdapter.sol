// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {IParticipationSource} from "./IParticipationSource.sol";

interface IVotingPowerAdapter {
    function source() external view returns (IParticipationSource);

    function participationIdOf(address participant) external view returns (bytes32 participationId);

    function lockConfigurationUntil(uint64 lockedUntil) external;

    // Legacy valuation snapshot used by PreDAO.
    function createValuationSnapshot() external returns (bytes32 snapshotId, uint64 valuationTimestamp);

    // Configuration and valuation snapshots used by Main DAO.
    function createConfigurationSnapshot() external returns (bytes32 configurationSnapshotId);

    function createValuationSnapshot(bytes32 configurationSnapshotId)
        external
        returns (bytes32 snapshotId, uint64 valuationTimestamp);

    function getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 valuationSnapshotId,
        uint64 minimumParticipationAge
    ) external view returns (uint256 eligibleValue);

    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external;

    // Immutable participant-state snapshots used by Main DAO.
    function createParticipationSnapshot(
        bytes32 participationId,
        address participant,
        bytes32 snapshotLockId,
        uint64 minimumParticipationAge
    ) external returns (bytes32 participationSnapshotId, uint64 capturedAt);

    function finalizeParticipationSnapshot(bytes32 participationSnapshotId, bytes32 valuationSnapshotId)
        external
        returns (uint256 eligibleValue);

    function abortParticipationSnapshot(bytes32 participationSnapshotId) external;
}

