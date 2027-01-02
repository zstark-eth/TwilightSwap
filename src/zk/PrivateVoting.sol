// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {ProposalTypes} from "../core/ProposalTypes.sol";
import {IPrivateVoting} from "../interfaces/IPrivateVoting.sol";
import {IGovernanceCoreVoting} from "../interfaces/IGovernanceCoreVoting.sol";
import {IPrivateVotingProofVerifier} from "../interfaces/IPrivateVotingProofVerifier.sol";

contract PrivateVoting is IPrivateVoting {
    uint256 public constant PUBLIC_INPUT_COUNT = 53;

    uint256 private constant MERKLE_ROOT_INDEX = 0;
    uint256 private constant CONTEXT_INDEX = 1;
    uint256 private constant NULLIFIER_INDEX = 2;
    uint256 private constant ENCRYPTION_KEY_X_INDEX = 3;
    uint256 private constant ENCRYPTION_KEY_Y_INDEX = 4;

    uint256 private constant FOR_CIPHERTEXT_OFFSET = 5;
    uint256 private constant AGAINST_CIPHERTEXT_OFFSET = 21;
    uint256 private constant ATTACK_CIPHERTEXT_OFFSET = 37;
    uint256 private constant CIPHERTEXT_SIZE = 16;

    IGovernanceCoreVoting public immutable governanceCore;
    IPrivateVotingProofVerifier public immutable proofVerifier;

    mapping(uint256 proposalId => mapping(bytes32 nullifier => bool used))
        public
        override
        usedNullifiers;

    error InvalidGovernanceCore();
    error InvalidProofVerifier();

    error InvalidPublicInputCount(uint256 actual, uint256 expected);
    error PublicInputOutOfField(uint256 index, uint256 value);

    error ProposalNotInVoting(
        uint256 proposalId,
        ProposalTypes.Status currentStatus
    );
    error VotingPeriodEnded(uint256 proposalId, uint64 votingEndsAt);
    error MerkleRootNotFinalized(uint256 proposalId);
    error NoEligibleParticipants(uint256 proposalId);

    error MerkleRootMismatch(uint256 expected, uint256 actual);
    error ContextMismatch(uint256 expected, uint256 actual);
    error ElectionKeyMismatch();

    error InvalidNullifier();
    error NullifierAlreadyUsed(uint256 proposalId, bytes32 nullifier);
    error InvalidProof();

    constructor(address governanceCore_, address proofVerifier_) {
        if (
            governanceCore_ == address(0)
                || governanceCore_.code.length == 0
        ) {
            revert InvalidGovernanceCore();
        }

        if (
            proofVerifier_ == address(0)
                || proofVerifier_.code.length == 0
        ) {
            revert InvalidProofVerifier();
        }

        governanceCore = IGovernanceCoreVoting(governanceCore_);
        proofVerifier = IPrivateVotingProofVerifier(proofVerifier_);
    }

    function castVote(
        uint256 proposalId,
        bytes calldata proof,
        bytes32[] calldata publicInputs
    ) external override {
        if (publicInputs.length != PUBLIC_INPUT_COUNT) {
            revert InvalidPublicInputCount(
                publicInputs.length,
                PUBLIC_INPUT_COUNT
            );
        }

        ProposalTypes.Proposal memory proposal =
            governanceCore.getProposal(proposalId);

        _validateVotingState(proposalId, proposal);
        _validateFieldElements(publicInputs);
        _validateMerkleRoot(proposalId, publicInputs);
        _validateContext(proposalId, publicInputs);
        _validateElectionKey(proposal, publicInputs);

        bytes32 nullifier = publicInputs[NULLIFIER_INDEX];

        if (nullifier == bytes32(0)) {
            revert InvalidNullifier();
        }

        if (usedNullifiers[proposalId][nullifier]) {
            revert NullifierAlreadyUsed(proposalId, nullifier);
        }

        // A failed verifier call reverts this write atomically.
        usedNullifiers[proposalId][nullifier] = true;

        _verifyProof(proof, publicInputs);

        _emitEncryptedVote(proposalId, nullifier, publicInputs);
    }

    function _validateVotingState(
        uint256 proposalId,
        ProposalTypes.Proposal memory proposal
    ) private view {
        if (proposal.status != ProposalTypes.Status.MainDAVoting) {
            revert ProposalNotInVoting(proposalId, proposal.status);
        }

        if (block.timestamp >= proposal.mainDaoVotingEndsAt) {
            revert VotingPeriodEnded(
                proposalId,
                proposal.mainDaoVotingEndsAt
            );
        }

        if (proposal.eligibleParticipantCount == 0) {
            revert NoEligibleParticipants(proposalId);
        }

        if (!governanceCore.mainDAOMerkleRootFinalized(proposalId)) {
            revert MerkleRootNotFinalized(proposalId);
        }
    }

    function _validateFieldElements(
        bytes32[] calldata publicInputs
    ) private view {
        uint256 fieldModulus = governanceCore.BN254_FIELD_MODULUS();

        for (uint256 i; i < PUBLIC_INPUT_COUNT; ++i) {
            uint256 value = uint256(publicInputs[i]);

            if (value >= fieldModulus) {
                revert PublicInputOutOfField(i, value);
            }
        }
    }

    function _validateMerkleRoot(
        uint256 proposalId,
        bytes32[] calldata publicInputs
    ) private view {
        uint256 actualRoot = uint256(
            publicInputs[MERKLE_ROOT_INDEX]
        );

        uint256 expectedRoot =
            governanceCore.mainDAOMerkleRoot(proposalId);

        if (actualRoot != expectedRoot) {
            revert MerkleRootMismatch(expectedRoot, actualRoot);
        }
    }

    function _validateContext(
        uint256 proposalId,
        bytes32[] calldata publicInputs
    ) private view {
        uint256 actualContext = uint256(
            publicInputs[CONTEXT_INDEX]
        );

        uint256 expectedContext =
            governanceCore.getMainDAOMemberContext(proposalId);

        if (actualContext != expectedContext) {
            revert ContextMismatch(expectedContext, actualContext);
        }
    }

    function _validateElectionKey(
        ProposalTypes.Proposal memory proposal,
        bytes32[] calldata publicInputs
    ) private pure {
        uint256 actualKeyX = uint256(
            publicInputs[ENCRYPTION_KEY_X_INDEX]
        );

        uint256 actualKeyY = uint256(
            publicInputs[ENCRYPTION_KEY_Y_INDEX]
        );

        if (
            actualKeyX != proposal.mainDaoEncryptionKeyX
                || actualKeyY != proposal.mainDaoEncryptionKeyY
        ) {
            revert ElectionKeyMismatch();
        }
    }

    function _verifyProof(
        bytes calldata proof,
        bytes32[] calldata publicInputs
    ) private view {
        bool verified;

        try proofVerifier.verify(proof, publicInputs) returns (bool result) {
            verified = result;
        } catch {
            revert InvalidProof();
        }

        if (!verified) {
            revert InvalidProof();
        }
    }

    function _emitEncryptedVote(
        uint256 proposalId,
        bytes32 nullifier,
        bytes32[] calldata publicInputs
    ) private {
        bytes32[16] memory forCiphertext;
        bytes32[16] memory againstCiphertext;
        bytes32[16] memory attackCiphertext;

        for (uint256 i; i < CIPHERTEXT_SIZE; ++i) {
            forCiphertext[i] =
                publicInputs[FOR_CIPHERTEXT_OFFSET + i];

            againstCiphertext[i] =
                publicInputs[AGAINST_CIPHERTEXT_OFFSET + i];

            attackCiphertext[i] =
                publicInputs[ATTACK_CIPHERTEXT_OFFSET + i];
        }

        emit EncryptedVoteSubmitted(
            proposalId,
            nullifier,
            forCiphertext,
            againstCiphertext,
            attackCiphertext
        );
    }
}
