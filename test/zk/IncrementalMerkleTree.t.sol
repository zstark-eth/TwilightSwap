// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {Test} from "forge-std/Test.sol";

import {IncrementalMerkleTree} from "../../src/zk/IncrementalMerkleTree.sol";

import {LibPoseidon2Yul} from "../../lib/poseidon2-evm/src/bn254/yul/LibPoseidon2Yul.sol";

/// @dev Test-only wrapper around the storage-based Merkle tree library.
contract IncrementalMerkleTreeHarness {
    using IncrementalMerkleTree for IncrementalMerkleTree.Tree;

    IncrementalMerkleTree.Tree private _tree;

    uint256[11] private _zeroes;

    constructor() {
        uint256[11] memory computedZeroes = IncrementalMerkleTree.computeZeroes();

        for (uint256 i; i <= 10; ++i) {
            _zeroes[i] = computedZeroes[i];
        }

        _tree.initialize(_zeroes[10]);
    }

    function insert(uint256 leaf) external returns (uint32 index, uint256 newRoot) {
        return _tree.insert(leaf, _zeroes);
    }

    function finalize() external returns (uint256 finalRoot, uint32 finalizedLeafCount) {
        return _tree.finalize();
    }

    function root() external view returns (uint256) {
        return _tree.root;
    }

    function leafCount() external view returns (uint32) {
        return _tree.nextIndex;
    }

    function isFinalized() external view returns (bool) {
        return _tree.finalized;
    }

    function emptyRoot() external view returns (uint256) {
        return _zeroes[10];
    }

    function zeroAt(uint256 level) external view returns (uint256) {
        require(level <= 10, "Invalid level");
        return _zeroes[level];
    }

    // The following functions exist only to test library boundaries.

    function forceNextIndexForTest(uint32 index) external {
        _tree.nextIndex = index;
    }

    function initializeAgain() external {
        _tree.initialize(_zeroes[10]);
    }
}

contract IncrementalMerkleTreeTest is Test {
    uint256 private constant FIELD_MODULUS = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;

    IncrementalMerkleTreeHarness internal tree;

    function setUp() public {
        tree = new IncrementalMerkleTreeHarness();
    }

    // ---------------------------------------------------------------------
    // Initialization
    // ---------------------------------------------------------------------

    function testInitialRootIsCanonicalEmptyRoot() public view {
        assertEq(tree.root(), tree.emptyRoot());

        assertEq(tree.leafCount(), 0);
        assertFalse(tree.isFinalized());
    }

    function testEmptyLeafUsesDomainSix() public view {
        uint256 expected = LibPoseidon2Yul.hash_3(6, 0, 0);

        assertEq(tree.zeroAt(0), expected);
    }

    function testEmptySubtreeHashesUseOrderedNodeDomain() public view {
        uint256 zero0 = tree.zeroAt(0);

        uint256 expected = LibPoseidon2Yul.hash_3(5, zero0, zero0);

        assertEq(tree.zeroAt(1), expected);
    }

    function testRejectsSecondInitialization() public {
        vm.expectRevert(IncrementalMerkleTree.TreeAlreadyInitialized.selector);

        tree.initializeAgain();
    }

    // ---------------------------------------------------------------------
    // Insertion
    // ---------------------------------------------------------------------

    function testInsertsFirstLeaf() public {
        uint256 leaf = 123;

        (uint32 index, uint256 newRoot) = tree.insert(leaf);

        assertEq(index, 0);
        assertEq(tree.leafCount(), 1);
        assertEq(tree.root(), newRoot);
        assertNotEq(newRoot, tree.emptyRoot());
    }

    function testInsertsMultipleLeavesInSequence() public {
        (uint32 firstIndex,) = tree.insert(11);
        (uint32 secondIndex,) = tree.insert(22);
        (uint32 thirdIndex,) = tree.insert(33);

        assertEq(firstIndex, 0);
        assertEq(secondIndex, 1);
        assertEq(thirdIndex, 2);

        assertEq(tree.leafCount(), 3);
    }

    function testRootMatchesIndependentThreeLeafReconstruction() public {
        uint256 a = 11;
        uint256 b = 22;
        uint256 c = 33;

        tree.insert(a);
        tree.insert(b);
        tree.insert(c);

        // Level 1:
        uint256 left = LibPoseidon2Yul.hash_3(5, a, b);
        uint256 right = LibPoseidon2Yul.hash_3(5, c, tree.zeroAt(0));

        // Level 2:
        uint256 expectedRoot = LibPoseidon2Yul.hash_3(5, left, right);

        // Remaining levels contain empty right subtrees.
        for (uint256 level = 2; level < 10; ++level) {
            expectedRoot = LibPoseidon2Yul.hash_3(5, expectedRoot, tree.zeroAt(level));
        }

        assertEq(tree.root(), expectedRoot);
    }

    function testInsertionOrderChangesRoot() public {
        IncrementalMerkleTreeHarness secondTree = new IncrementalMerkleTreeHarness();

        tree.insert(11);
        tree.insert(22);

        secondTree.insert(22);
        secondTree.insert(11);

        assertNotEq(tree.root(), secondTree.root());
    }

    function testRejectsLeafOutsideBN254Field() public {
        vm.expectRevert(abi.encodeWithSelector(IncrementalMerkleTree.InvalidLeaf.selector, FIELD_MODULUS));

        tree.insert(FIELD_MODULUS);
    }

    function testRejectsIndexAtCapacity() public {
        tree.forceNextIndexForTest(1_024);

        vm.expectRevert(IncrementalMerkleTree.TreeFull.selector);

        tree.insert(123);
    }

    function testAcceptsLastAvailableIndex() public {
        tree.forceNextIndexForTest(1_023);

        (uint32 index, uint256 newRoot) = tree.insert(123);

        assertEq(index, 1_023);
        assertEq(tree.leafCount(), 1_024);
        assertEq(tree.root(), newRoot);

        vm.expectRevert(IncrementalMerkleTree.TreeFull.selector);
        tree.insert(456);
    }

    // ---------------------------------------------------------------------
    // Finalization
    // ---------------------------------------------------------------------

    function testCanFinalizeEmptyTree() public {
        (uint256 finalRoot, uint32 count) = tree.finalize();

        assertEq(finalRoot, tree.emptyRoot());
        assertEq(count, 0);
        assertTrue(tree.isFinalized());
    }

    function testFinalizationPreservesRootAndLeafCount() public {
        tree.insert(11);
        tree.insert(22);

        uint256 rootBeforeFinalization = tree.root();

        (uint256 finalRoot, uint32 count) = tree.finalize();

        assertEq(finalRoot, rootBeforeFinalization);
        assertEq(count, 2);
        assertTrue(tree.isFinalized());
    }

    function testCannotInsertAfterFinalization() public {
        tree.insert(11);
        tree.finalize();

        vm.expectRevert(IncrementalMerkleTree.TreeAlreadyFinalized.selector);

        tree.insert(22);
    }

    function testCannotFinalizeTwice() public {
        tree.finalize();

        vm.expectRevert(IncrementalMerkleTree.TreeAlreadyFinalized.selector);

        tree.finalize();
    }
}
