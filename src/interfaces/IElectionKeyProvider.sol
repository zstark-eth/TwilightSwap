// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

interface IElectionKeyProvider {
    function getElectionPublicKey(uint256 proposalId)
        external
        view
        returns (uint256 publicKeyX, uint256 publicKeyY, bool available);
}
