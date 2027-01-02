// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {IElectionKeyProvider} from "../../src/interfaces/IElectionKeyProvider.sol";

contract MockElectionKeyProvider is IElectionKeyProvider {
    struct ElectionKey {
        uint256 publicKeyX;
        uint256 publicKeyY;
        bool available;
    }

    mapping(uint256 proposalId => ElectionKey) private _electionKeys;

    function setElectionPublicKey(
        uint256 proposalId,
        uint256 publicKeyX,
        uint256 publicKeyY
    ) external {
        _electionKeys[proposalId] = ElectionKey({
            publicKeyX: publicKeyX,
            publicKeyY: publicKeyY,
            available: true
        });
    }

    function getElectionPublicKey(uint256 proposalId)
        external
        view
        returns (uint256 publicKeyX, uint256 publicKeyY, bool available)
    {
        ElectionKey storage electionKey = _electionKeys[proposalId];

        return (
            electionKey.publicKeyX,
            electionKey.publicKeyY,
            electionKey.available
        );
    }
}
