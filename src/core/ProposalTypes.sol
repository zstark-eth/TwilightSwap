// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

library ProposalTypes {
    enum Status {
        None,
        PreDAO,
        PreDAOPassed,
        PreDAOFailed,
        MainDAORegistration,
        MainDAORegistrationClosed,
        MainDAORegistrationFinalizing,
        MainDAORegistrationFinalized,
        MainDAVoting,
        UnderReview,
        Executed,
        Cancelled,
        MainDAORegistrationAborting,
        MainDAORegistrationAborted,
        MainDAVotingClosed
    }

    struct MainDAORegistration {
        address participant;
        bytes32 participationSnapshotId;
        uint256 memberCommitment;
        uint256 eligibleValue;
        uint64 registeredAt;
        bool registered;
        bool finalized;
        bool eligible;
        bool aborted;
    }

    struct Proposal {
        address proposer;
        bytes32 contentHash;
        string metadataURI;

        bytes32 proposerSnapshotId;
        uint64 proposerSnapshotTimestamp;

        bytes32 mainDaoConfigurationSnapshotId;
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

        // Main DAO registration and finalization progress.
        uint32 registeredParticipantCount;
        uint32 finalizedParticipantCount;
        uint32 eligibleParticipantCount;
        uint32 finalizationCursor;

        Status status;

        // Main DAO private voting configuration.
        uint256 mainDaoEncryptionKeyX;
        uint256 mainDaoEncryptionKeyY;
        uint64 mainDaoVotingStartedAt;
        uint64 mainDaoVotingEndsAt;
    }
}
