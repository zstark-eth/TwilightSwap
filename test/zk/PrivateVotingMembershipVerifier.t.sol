// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";
import {HonkVerifier} from "../../src/zk/PrivateVotingMembershipVerifier.sol";

contract PrivateVotingMembershipVerifierTest is Test {
    string private constant PROOF_PATH =
        "circuits/target/four_limb_membership_proof/proof";

    string private constant PUBLIC_INPUTS_PATH =
        "circuits/target/four_limb_membership_proof/public_inputs";

    string private constant HIGH_WEIGHT_PROOF_PATH =
        "circuits/target/high_weight_membership_proof_v2/proof";

    string private constant HIGH_WEIGHT_PUBLIC_INPUTS_PATH =
        "circuits/target/high_weight_membership_proof_v2/public_inputs";

    uint256 private constant PUBLIC_INPUT_COUNT = 53;

    HonkVerifier private verifier;

    function setUp() public {
        verifier = new HonkVerifier();
    }

    function _loadProof() internal view returns (bytes memory) {
        return _loadProof(PROOF_PATH);
    }

    function _loadProof(string memory path) internal view returns (bytes memory) {
        return vm.readFileBinary(path);
    }

    function _loadPublicInputs() internal view returns (bytes32[] memory inputs) {
        return _loadPublicInputs(PUBLIC_INPUTS_PATH);
    }

    function _loadPublicInputs(string memory path)
        internal
        view
        returns (bytes32[] memory inputs)
    {
        bytes memory raw = vm.readFileBinary(path);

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

    function testGeneratedFourLimbProofVerifiesOnEVM() public view {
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

        assertEq(
            publicInputs[3],
            bytes32(uint256(0x2c39bbbde2d0ffcb5c4317dcbfa1771cf554a2f33c647446632fa707a5bf5f3f))
        );
        assertEq(
            publicInputs[4],
            bytes32(uint256(0x2b9c81935298af5ebe22f1a7279bb76781e6cadba3fb6c5c41ed942392dc687c))
        );

        assertTrue(verifier.verify(proof, publicInputs));
    }

    function testGeneratedHighWeightFourLimbProofVerifiesOnEVM() public view {
        bytes memory proof = _loadProof(HIGH_WEIGHT_PROOF_PATH);
        bytes32[] memory publicInputs =
            _loadPublicInputs(HIGH_WEIGHT_PUBLIC_INPUTS_PATH);

        assertEq(
            publicInputs[0],
            bytes32(uint256(0x018cf206b88599a3d7b31e134c2c969bcc5c51959e69e0e83772915c02730968))
        );
        assertEq(publicInputs[1], bytes32(uint256(33)));
        assertEq(
            publicInputs[2],
            bytes32(uint256(0x239bdf9906a6e3bcbad2b6cb3fc1490dd2c645be5072e20a7705c2e8dff250c7))
        );

        assertEq(
            publicInputs[3],
            bytes32(uint256(0x2c39bbbde2d0ffcb5c4317dcbfa1771cf554a2f33c647446632fa707a5bf5f3f))
        );
        assertEq(
            publicInputs[4],
            bytes32(uint256(0x2b9c81935298af5ebe22f1a7279bb76781e6cadba3fb6c5c41ed942392dc687c))
        );

        // Verify the encrypted message point for each non-zero weight limb.
        assertEq(
            publicInputs[7],
            bytes32(uint256(0x2ce818cbe26cf44abcd0acf40cdccd5be059c1fd0c933c74b91de0c146caa469))
        );
        assertEq(
            publicInputs[8],
            bytes32(uint256(0x2150f9fdb367dc3184efb96d624cd622efd08ca71bf37879a50c4fcdaa2a9d84))
        );
        assertEq(
            publicInputs[11],
            bytes32(uint256(0x080f836668538ba7dd907900d17e8f533839409f21cad93370e56d7d0a5b67ba))
        );
        assertEq(
            publicInputs[12],
            bytes32(uint256(0x25561c17258b2debbfaef32586d0d0ba5ebfc282db6b35b2704c510d153f92ce))
        );
        assertEq(
            publicInputs[15],
            bytes32(uint256(0x2ef971cdd05b01925d0be15279b1b6f5a15aa4d9e83dd01b6e8fcac3971bc631))
        );
        assertEq(
            publicInputs[16],
            bytes32(uint256(0x1833a2ba0fbd3c2109e943bab2210e00e22fb4534c6ce89263135c767ac3b12b))
        );
        assertEq(
            publicInputs[19],
            bytes32(uint256(0x1489c8a06962fd414585e20e90a1a28786b3fc5ec8e1c201257180d1e1b1c829))
        );
        assertEq(
            publicInputs[20],
            bytes32(uint256(0x045737ca702060f29d616eb46f55ead8bb17801a6787f7ae59a1efa8e4e788c3))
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

    function testTamperedForCiphertextIsRejected() public {
        _assertTamperedInputRejected(7);
    }

    function testTamperedAgainstCiphertextIsRejected() public {
        _assertTamperedInputRejected(31);
    }

    function testTamperedAttackCiphertextIsRejected() public {
        _assertTamperedInputRejected(52);
    }

    function _assertTamperedInputRejected(uint256 inputIndex) internal {
        bytes memory proof = _loadProof();
        bytes32[] memory publicInputs = _loadPublicInputs();

        publicInputs[inputIndex] = bytes32(uint256(publicInputs[inputIndex]) + 1);

        vm.expectRevert();
        verifier.verify(proof, publicInputs);
    }
}
