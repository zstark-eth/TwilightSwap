// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

interface IParticipationSource {
    /// @notice Returns a unique identifier for this participation source.
    function sourceType() external view returns (bytes32);

    /// @notice Locks a participation until the specified absolute timestamp.
    /// @dev Only the authorized adapter may call this function.
    ///      Implementations must never shorten an existing lock.
    function lockParticipation(bytes32 participationId, uint64 lockedUntil) external;

    /// @notice Returns the timestamp until which participation is locked.
    function participationLockedUntil(bytes32 participationId) external view returns (uint64);
}
