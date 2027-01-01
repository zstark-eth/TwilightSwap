// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";
import {HonkVerifier} from "../../src/zk/PrivateVotingMembershipVerifier.sol";

contract PrivateVotingMembershipVerifierTest is Test {
    string private constant PROOF_PATH =
        "circuits/target/membership_proof/proof";

    string private constant PUBLIC_INPUTS_PATH =
        "circuits/target/membership_proof/public_inputs";

    uint256 private constant PUBLIC_INPUT_COUNT = 3;

    HonkVerifier private verifier;

    function setUp() public {
        verifier = new HonkVerifier();
    }

    function _loadProof() internal view returns (bytes memory) {
        return vm.readFileBinary(PROOF_PATH);
    }

    function _loadPublicInputs() internal view returns (bytes32[] memory inputs) {
        bytes memory raw = vm.readFileBinary(PUBLIC_INPUTS_PATH);

        assertEq(raw.length, PUBLIC_INPUT_COUNT * 32);

        inputs = new bytes32[](PUBLIC_INPUT_COUNT);

        for (uint256 i; i < PUBLIC_INPUT_COUNT; ++i) {
            bytes32 input;

            assembly {
                input := mload(add(add(raw, 0x20), mul(i, 0x20)))
            }

            inputs[i] = input;
        }
    }

    function testGeneratedMembershipProofVerifiesOnEVM() public view {
        bytes memory proof = _loadProof();
        bytes32[] memory publicInputs = _loadPublicInputs();

        assertEq(
            publicInputs[0],
            bytes32(uint256(0x1f99a14518786f8ca8671cfbfd045517d62b25b4cbf137e02616ad3e54626bf5))
        );

        assertEq(publicInputs[1], bytes32(uint256(33)));

        assertEq(
            publicInputs[2],
            bytes32(uint256(0x239bdf9906a6e3bcbad2b6cb3fc1490dd2c645be5072e20a7705c2e8dff250c7))
        );

        assertTrue(verifier.verify(proof, publicInputs));
    }

    function testTamperedMerkleRootIsRejected() public {
        bytes memory proof = _loadProof();
        bytes32[] memory publicInputs = _loadPublicInputs();

        publicInputs[0] = bytes32(uint256(publicInputs[0]) + 1);

        vm.expectRevert();

        verifier.verify(proof, publicInputs);
    }
}
