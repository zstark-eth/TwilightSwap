// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {LibPoseidon2Yul} from "../../lib/poseidon2-evm/src/bn254/yul/LibPoseidon2Yul.sol";

contract Poseidon2HashTest {
    /// @dev Same known-answer vector used by the Noir circuit.
    function testPoseidon2Hash3MatchesNoirVector() public pure {
        uint256 actual = LibPoseidon2Yul.hash_3(0, 0, 0);

        assert(actual == 0x2a5de47ed300af27b706aaa14762fc468f5cfc16cd8116eb6b09b0f2643ca2b9);
    }

    function testPoseidon2DomainSeparation() public pure {
        uint256 secretHash = LibPoseidon2Yul.hash_3(1, 0, 0);
        uint256 memberHash = LibPoseidon2Yul.hash_3(2, 0, 0);
        uint256 nullifierHash = LibPoseidon2Yul.hash_3(3, 0, 0);

        assert(secretHash != memberHash);
        assert(secretHash != nullifierHash);
        assert(memberHash != nullifierHash);
    }

    function testPoseidon2HashIsDeterministic() public pure {
        uint256 first = LibPoseidon2Yul.hash_3(4, 123, 456);
        uint256 second = LibPoseidon2Yul.hash_3(4, 123, 456);

        assert(first == second);
    }
}
