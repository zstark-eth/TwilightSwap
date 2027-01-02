// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {ProposalTypes} from "../core/ProposalTypes.sol";

interface IGovernanceCoreVoting {
    function getProposal(uint256 proposalId)
        external
        view
        returns (ProposalTypes.Proposal memory);

    function getMainDAOMemberContext(uint256 proposalId)
        external
        view
        returns (uint256);

    function mainDAOMerkleRoot(uint256 proposalId)
        external
        view
        returns (uint256);

    function mainDAOMerkleRootFinalized(uint256 proposalId)
        external
        view
        returns (bool);

    function BN254_FIELD_MODULUS()
        external
        view
        returns (uint256);
}
