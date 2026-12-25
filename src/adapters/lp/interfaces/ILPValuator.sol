// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

interface ILPValuator {
    /// @notice Creates a snapshot for every currently whitelisted pool.
    function createSnapshot() external returns (bytes32 snapshotId);

    function snapshotExists(bytes32 snapshotId) external view returns (bool);

    function snapshotTimestamp(bytes32 snapshotId) external view returns (uint64);

    /// @notice Returns the USD value of an LP position at a snapshot.
    /// @dev The returned value uses 18 decimals. 1e18 represents 1 USD.
    function getLPValue(bytes32 snapshotId, address pool, uint256 lpAmount) external view returns (uint256 valueUsd);
}
