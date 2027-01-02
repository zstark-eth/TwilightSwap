// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";

import {ProposalTypes} from "../../src/core/ProposalTypes.sol";
import {IPrivateVoting} from "../../src/interfaces/IPrivateVoting.sol";
import {PrivateVoting} from "../../src/zk/PrivateVoting.sol";
import {HonkVerifier} from "../../src/zk/PrivateVotingMembershipVerifier.sol";

import {MockGovernanceCoreVoting} from "../mocks/MockGovernanceCoreVoting.sol";

contract PrivateVotingTest is Test {
    uint256 private constant PROPOSAL_ID = 7;
    uint256 private constant PUBLIC_INPUT_COUNT = 53;
    uint256 private constant CIPHERTEXT_SIZE = 16;

    uint256 private constant FOR_OFFSET = 5;
    uint256 private constant AGAINST_OFFSET = 21;
    uint256 private constant ATTACK_OFFSET = 37;

    string private constant PROOF_PATH =
        "circuits/target/four_limb_membership_proof/proof";

    string private constant PUBLIC_INPUTS_PATH =
        "circuits/target/four_limb_membership_proof/public_inputs";

    bytes private proof;
    bytes32[] private publicInputs;

    MockGovernanceCoreVoting private governance;
    HonkVerifier private verifier;
    PrivateVoting private privateVoting;

    function setUp() public {
        vm.warp(1_700_000_000);

        proof = vm.readFileBinary(PROOF_PATH);
        publicInputs = _loadPublicInputs();

        governance = new MockGovernanceCoreVoting();
        verifier = new HonkVerifier();

        ProposalTypes.Proposal memory proposal;

        proposal.status = ProposalTypes.Status.MainDAVoting;
        proposal.eligibleParticipantCount = 1;
        proposal.mainDaoEncryptionKeyX = uint256(publicInputs[3]);
        proposal.mainDaoEncryptionKeyY = uint256(publicInputs[4]);
        proposal.mainDaoVotingStartedAt = uint64(block.timestamp);
        proposal.mainDaoVotingEndsAt = uint64(block.timestamp + 3 days);

        governance.setProposal(proposal);
        governance.setMerkleRoot(uint256(publicInputs[0]), true);
        governance.setMemberContext(uint256(publicInputs[1]));

        privateVoting = new PrivateVoting(
            address(governance),
            address(verifier)
        );
    }

    function _loadPublicInputs()
        private
        view
        returns (bytes32[] memory inputs)
    {
        bytes memory raw = vm.readFileBinary(PUBLIC_INPUTS_PATH);

        assertEq(raw.length, PUBLIC_INPUT_COUNT * 32);

        inputs = new bytes32[](PUBLIC_INPUT_COUNT);

        for (uint256 i; i < PUBLIC_INPUT_COUNT; ++i) {
            bytes32 input;

            assembly ("memory-safe") {
                input := mload(add(add(raw, 0x20), mul(i, 0x20)))
            }

            inputs[i] = input;
        }
    }

    function _ciphertext(uint256 offset)
        private
        view
        returns (bytes32[16] memory result)
    {
        for (uint256 i; i < CIPHERTEXT_SIZE; ++i) {
            result[i] = publicInputs[offset + i];
        }
    }

    function testValidProofMarksNullifierAndEmitsCiphertext() public {
        bytes32 nullifier = publicInputs[2];

        vm.expectEmit(true, true, false, true, address(privateVoting));

        emit IPrivateVoting.EncryptedVoteSubmitted(
            PROPOSAL_ID,
            nullifier,
            _ciphertext(FOR_OFFSET),
            _ciphertext(AGAINST_OFFSET),
            _ciphertext(ATTACK_OFFSET)
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);

        assertTrue(privateVoting.usedNullifiers(PROPOSAL_ID, nullifier));
    }

    function testRejectsReusedNullifier() public {
        bytes32 nullifier = publicInputs[2];

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.NullifierAlreadyUsed.selector,
                PROPOSAL_ID,
                nullifier
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsWrongPublicInputCount() public {
        publicInputs.push(bytes32(0));

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.InvalidPublicInputCount.selector,
                54,
                PUBLIC_INPUT_COUNT
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsNonVotingProposal() public {
        governance.setProposalStatus(
            ProposalTypes.Status.MainDAORegistrationFinalized
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.ProposalNotInVoting.selector,
                PROPOSAL_ID,
                ProposalTypes.Status.MainDAORegistrationFinalized
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsVoteAfterDeadline() public {
        governance.setVotingEndsAt(uint64(block.timestamp));

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.VotingPeriodEnded.selector,
                PROPOSAL_ID,
                uint64(block.timestamp)
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsUnfinalizedMerkleRoot() public {
        governance.setMerkleRoot(uint256(publicInputs[0]), false);

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.MerkleRootNotFinalized.selector,
                PROPOSAL_ID
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsProposalWithoutEligibleParticipants() public {
        governance.setEligibleParticipantCount(0);

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.NoEligibleParticipants.selector,
                PROPOSAL_ID
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsMerkleRootMismatch() public {
        uint256 expectedRoot = uint256(publicInputs[0]);
        uint256 actualRoot = expectedRoot + 1;

        publicInputs[0] = bytes32(actualRoot);

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.MerkleRootMismatch.selector,
                expectedRoot,
                actualRoot
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsContextMismatch() public {
        uint256 expectedContext = uint256(publicInputs[1]);
        uint256 actualContext = expectedContext + 1;

        publicInputs[1] = bytes32(actualContext);

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.ContextMismatch.selector,
                expectedContext,
                actualContext
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsElectionKeyMismatch() public {
        publicInputs[3] = bytes32(uint256(publicInputs[3]) + 1);

        vm.expectRevert(PrivateVoting.ElectionKeyMismatch.selector);

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsPublicInputOutsideField() public {
        uint256 modulus = governance.BN254_FIELD_MODULUS();

        publicInputs[10] = bytes32(modulus);

        vm.expectRevert(
            abi.encodeWithSelector(
                PrivateVoting.PublicInputOutOfField.selector,
                10,
                modulus
            )
        );

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testRejectsZeroNullifier() public {
        publicInputs[2] = bytes32(0);

        vm.expectRevert(PrivateVoting.InvalidNullifier.selector);

        privateVoting.castVote(PROPOSAL_ID, proof, publicInputs);
    }

    function testInvalidProofDoesNotConsumeNullifier() public {
        bytes32 nullifier = publicInputs[2];

        bytes memory tamperedProof = proof;
        tamperedProof[0] = bytes1(uint8(tamperedProof[0]) ^ 1);

        vm.expectRevert(PrivateVoting.InvalidProof.selector);

        privateVoting.castVote(
            PROPOSAL_ID,
            tamperedProof,
            publicInputs
        );

        assertFalse(privateVoting.usedNullifiers(PROPOSAL_ID, nullifier));
    }
}
