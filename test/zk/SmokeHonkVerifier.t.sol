// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";
import {HonkVerifier} from "../../src/zk/SmokeHonkVerifier.sol";

contract SmokeHonkVerifierTest is Test {
    HonkVerifier internal verifier;

    function setUp() public {
        verifier = new HonkVerifier();
    }

    function _loadProofAndPublicInputs() internal view returns (bytes memory proof, bytes32[] memory publicInputs) {
        proof = vm.readFileBinary("circuits/target/proof");

        bytes memory encodedInputs = vm.readFileBinary("circuits/target/public_inputs");

        require(encodedInputs.length == 32, "Unexpected public input length");

        publicInputs = new bytes32[](1);
        publicInputs[0] = abi.decode(encodedInputs, (bytes32));
    }

    function testGeneratedProofVerifiesOnEVM() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _loadProofAndPublicInputs();

        assertTrue(verifier.verify(proof, publicInputs));
    }

    function testTamperedProofIsRejected() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _loadProofAndPublicInputs();

        proof[100] = bytes1(uint8(proof[100]) ^ 1);

        (bool success, bytes memory result) =
            address(verifier).staticcall(abi.encodeWithSelector(verifier.verify.selector, proof, publicInputs));

        assertTrue(!success || !abi.decode(result, (bool)));
    }

    function testTamperedPublicInputIsRejected() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _loadProofAndPublicInputs();

        publicInputs[0] = bytes32(uint256(publicInputs[0]) ^ 1);

        (bool success, bytes memory result) =
            address(verifier).staticcall(abi.encodeWithSelector(verifier.verify.selector, proof, publicInputs));

        assertTrue(!success || !abi.decode(result, (bool)));
    }

    function testIncorrectPublicInputCountIsRejected() public {
        (bytes memory proof,) = _loadProofAndPublicInputs();

        bytes32[] memory emptyInputs = new bytes32[](0);

        (bool success,) =
            address(verifier).staticcall(abi.encodeWithSelector(verifier.verify.selector, proof, emptyInputs));

        assertFalse(success);
    }
}
