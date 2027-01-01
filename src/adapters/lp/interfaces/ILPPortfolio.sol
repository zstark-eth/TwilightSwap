// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {IParticipationSource} from "../../../interfaces/IParticipationSource.sol";
import {LPPortfolioTypes} from "../LPPortfolioTypes.sol";

interface ILPPortfolio is IParticipationSource {
    function portfolioOf(address account) external view returns (uint256 tokenId);

    function portfolioOwner(uint256 tokenId) external view returns (address);

    function positionCount(uint256 tokenId) external view returns (uint256);

    function positionAt(uint256 tokenId, uint256 index) external view returns (LPPortfolioTypes.Position memory);

    function lastTransferAt(uint256 tokenId) external view returns (uint64);

    function isPoolWhitelisted(address pool) external view returns (bool);

    function whitelistedPoolCount() external view returns (uint256);

    function whitelistedPoolAt(uint256 index) external view returns (address);

    function setPoolWhitelisted(address pool, bool isWhitelisted) external;

    function lockConfigurationUntil(uint64 lockedUntil) external;

    function lockParticipationForSnapshot(bytes32 participationId, bytes32 snapshotLockId) external;

    function releaseParticipationSnapshotLock(bytes32 participationId, bytes32 snapshotLockId) external;

    function activeSnapshotLockCount(uint256 tokenId) external view returns (uint256);
}
