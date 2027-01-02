// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

interface IPrivateVoting {
    event EncryptedVoteSubmitted(
        uint256 indexed proposalId,
        bytes32 indexed nullifier,
        bytes32[16] forCiphertext,
        bytes32[16] againstCiphertext,
        bytes32[16] attackCiphertext
    );

    function castVote(
        uint256 proposalId,
        bytes calldata proof,
        bytes32[] calldata publicInputs
    ) external;

    function usedNullifiers(uint256 proposalId, bytes32 nullifier)
        external
        view
        returns (bool);
}
