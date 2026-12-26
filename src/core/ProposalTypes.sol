// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

library ProposalTypes {
    enum Status {
        None,
        PreDAO,
        PreDAOPassed,
        PreDAOFailed,
        MainDAORegistration,
        MainDAVoting,
        UnderReview,
        Executed,
        Cancelled
    }

    struct Proposal {
        address proposer;
        bytes32 contentHash;
        string metadataURI;

        bytes32 proposerSnapshotId;
        uint64 proposerSnapshotTimestamp;

        uint64 createdAt;
        uint64 preDaoEndsAt;
        uint64 mainDaoStartsAt;

        // Governance parameters frozen at proposal creation.
        uint256 minimumProposerValue;
        uint64 minimumParticipationAge;
        uint32 requiredSupporters;
        uint256 minimumSupporterValue;

        uint32 supporterCount;

        Status status;
    }
}
