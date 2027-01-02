// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

interface IPrivateVotingProofVerifier {
    function verify(
        bytes calldata proof,
        bytes32[] calldata publicInputs
    ) external view returns (bool);
}
