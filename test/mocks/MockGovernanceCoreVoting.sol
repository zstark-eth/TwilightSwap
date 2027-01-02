// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {ProposalTypes} from "../../src/core/ProposalTypes.sol";
import {IGovernanceCoreVoting} from "../../src/interfaces/IGovernanceCoreVoting.sol";

contract MockGovernanceCoreVoting is IGovernanceCoreVoting {
    uint256 public constant override BN254_FIELD_MODULUS =
        0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;

    ProposalTypes.Proposal private _proposal;

    uint256 private _merkleRoot;
    uint256 private _memberContext;
    bool private _merkleRootFinalized;

    function setProposal(ProposalTypes.Proposal calldata proposal_) external {
        _proposal = proposal_;
    }

    function setProposalStatus(ProposalTypes.Status status) external {
        _proposal.status = status;
    }

    function setVotingEndsAt(uint64 endsAt) external {
        _proposal.mainDaoVotingEndsAt = endsAt;
    }

    function setEligibleParticipantCount(uint32 count) external {
        _proposal.eligibleParticipantCount = count;
    }

    function setElectionKey(uint256 publicKeyX, uint256 publicKeyY) external {
        _proposal.mainDaoEncryptionKeyX = publicKeyX;
        _proposal.mainDaoEncryptionKeyY = publicKeyY;
    }

    function setMerkleRoot(uint256 root, bool finalized) external {
        _merkleRoot = root;
        _merkleRootFinalized = finalized;
    }

    function setMemberContext(uint256 context) external {
        _memberContext = context;
    }

    function getProposal(uint256)
        external
        view
        override
        returns (ProposalTypes.Proposal memory)
    {
        return _proposal;
    }

    function getMainDAOMemberContext(uint256)
        external
        view
        override
        returns (uint256)
    {
        return _memberContext;
    }

    function mainDAOMerkleRoot(uint256)
        external
        view
        override
        returns (uint256)
    {
        return _merkleRoot;
    }

    function mainDAOMerkleRootFinalized(uint256)
        external
        view
        override
        returns (bool)
    {
        return _merkleRootFinalized;
    }
}
