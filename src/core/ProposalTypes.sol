// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

library ProposalTypes {
    enum Status {
        None,
        PreDAO,
        PreDAOPassed,
        PreDAOFailed,
        MainDAORegistration,
        MainDAORegistrationClosed,
        MainDAVoting,
        UnderReview,
        Executed,
        Cancelled
    }

    struct MainDAORegistration {
        address participant;
        uint256 eligibleValue;
        uint64 registeredAt;
        bool registered;
    }

    struct Proposal {
        address proposer;
        bytes32 contentHash;
        string metadataURI;

        bytes32 proposerSnapshotId;
        uint64 proposerSnapshotTimestamp;

        bytes32 mainDaoSnapshotId;
        uint64 mainDaoSnapshotTimestamp;

        uint64 createdAt;
        uint64 preDaoEndsAt;
        uint64 mainDaoStartsAt;

        uint64 mainDaoRegistrationStartedAt;
        uint64 mainDaoRegistrationEndsAt;

        // Governance parameters frozen at proposal creation.
        uint256 minimumProposerValue;
        uint64 minimumParticipationAge;
        uint32 requiredSupporters;
        uint256 minimumSupporterValue;

        uint32 supporterCount;
        uint32 registeredParticipantCount;

        Status status;
    }
}
