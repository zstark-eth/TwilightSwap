// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

interface ILPValuator {
    /// @notice Captures the current pool whitelist and asset configuration.
    function createConfigurationSnapshot() external returns (bytes32 configurationSnapshotId);

    /// @notice Creates a valuation snapshot using the current configuration.
    function createSnapshot() external returns (bytes32 snapshotId);

    /// @notice Creates a valuation snapshot using a previously captured configuration.
    function createSnapshot(bytes32 configurationSnapshotId) external returns (bytes32 snapshotId);

    function configurationSnapshotExists(bytes32 configurationSnapshotId) external view returns (bool);

    function snapshotExists(bytes32 snapshotId) external view returns (bool);

    function snapshotTimestamp(bytes32 snapshotId) external view returns (uint64);

    function poolIncludedInSnapshot(bytes32 snapshotId, address pool) external view returns (bool);

    /// @notice Returns the USD value of an LP position at a snapshot.
    /// @dev 18 decimals. 1e18 represents 1 USD.
    function getLPValue(bytes32 snapshotId, address pool, uint256 lpAmount) external view returns (uint256 valueUsd);

    function lockConfigurationUntil(uint64 lockedUntil) external;
}
