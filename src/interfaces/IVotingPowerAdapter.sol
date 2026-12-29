// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {IParticipationSource} from "./IParticipationSource.sol";

interface IVotingPowerAdapter {
    function source() external view returns (IParticipationSource);

    function participationIdOf(address participant) external view returns (bytes32 participationId);

    function createValuationSnapshot() external returns (bytes32 snapshotId, uint64 valuationTimestamp);

    function getEligibleValue(
        bytes32 participationId,
        address participant,
        uint64 valuationTimestamp,
        bytes32 valuationSnapshotId,
        uint64 minimumParticipationAge
    ) external view returns (uint256 eligibleValue);

    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external;

    function lockConfigurationUntil(uint64 lockedUntil) external;
}
