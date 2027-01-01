// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {LibPoseidon2Yul} from "../../lib/poseidon2-evm/src/bn254/yul/LibPoseidon2Yul.sol";

/// @title IncrementalMerkleTree
/// @notice Fixed-depth append-only Poseidon2 Merkle tree.
/// @dev The tree stores only its current root and filled subtrees.
///      Leaves are reconstructed off-chain from finalized DAO registrations.
library IncrementalMerkleTree {
    uint32 internal constant TREE_DEPTH = 10;
    uint32 internal constant TREE_CAPACITY = 1_024;

    uint256 internal constant FIELD_MODULUS = 0x30644e72e131a029b85045b68181585d2833e84879b9709143e1f593f0000001;

    uint256 internal constant EMPTY_LEAF_DOMAIN = 6;
    uint256 internal constant NODE_DOMAIN = 5;

    error TreeAlreadyInitialized();
    error TreeNotInitialized();
    error TreeAlreadyFinalized();
    error TreeFull();
    error InvalidLeaf(uint256 leaf);
    error InvalidEmptyRoot(uint256 root);

    struct Tree {
        uint32 nextIndex;
        uint256 root;
        uint256[10] filledSubtrees;
        bool initialized;
        bool finalized;
    }

    /// @notice Computes the canonical empty subtree hash at every level.
    /// @dev zeroes[0] is the empty leaf.
    ///      zeroes[i + 1] is the hash of two empty subtrees at level i.
    function computeZeroes() internal pure returns (uint256[11] memory zeroes) {
        zeroes[0] = LibPoseidon2Yul.hash_3(EMPTY_LEAF_DOMAIN, 0, 0);

        for (uint256 level; level < TREE_DEPTH; ++level) {
            zeroes[level + 1] = LibPoseidon2Yul.hash_3(NODE_DOMAIN, zeroes[level], zeroes[level]);
        }
    }

    /// @notice Initializes a proposal's tree with its canonical empty root.
    function initialize(Tree storage self, uint256 emptyRoot) internal {
        if (self.initialized) {
            revert TreeAlreadyInitialized();
        }

        if (emptyRoot >= FIELD_MODULUS) {
            revert InvalidEmptyRoot(emptyRoot);
        }

        self.root = emptyRoot;
        self.initialized = true;
    }

    /// @notice Appends one leaf and updates the incremental Merkle root.
    /// @param self The proposal's tree storage.
    /// @param leaf The canonical BN254 field element to insert.
    /// @param zeroes Precomputed empty subtree hashes.
    /// @return insertedIndex The zero-based position assigned to the leaf.
    /// @return newRoot The updated Merkle root.
    function insert(Tree storage self, uint256 leaf, uint256[11] storage zeroes)
        internal
        returns (uint32 insertedIndex, uint256 newRoot)
    {
        if (!self.initialized) {
            revert TreeNotInitialized();
        }

        if (self.finalized) {
            revert TreeAlreadyFinalized();
        }

        if (leaf >= FIELD_MODULUS) {
            revert InvalidLeaf(leaf);
        }

        uint32 index = self.nextIndex;

        if (index >= TREE_CAPACITY) {
            revert TreeFull();
        }

        uint256 currentHash = leaf;
        uint32 currentIndex = index;

        for (uint256 level; level < TREE_DEPTH; ++level) {
            if ((currentIndex & 1) == 0) {
                // The current node is on the left.
                self.filledSubtrees[level] = currentHash;

                currentHash = LibPoseidon2Yul.hash_3(NODE_DOMAIN, currentHash, zeroes[level]);
            } else {
                // The current node is on the right.
                currentHash = LibPoseidon2Yul.hash_3(NODE_DOMAIN, self.filledSubtrees[level], currentHash);
            }

            currentIndex >>= 1;
        }

        self.nextIndex = index + 1;
        self.root = currentHash;

        return (index, currentHash);
    }

    /// @notice Permanently freezes the tree against further insertions.
    function finalize(Tree storage self) internal returns (uint256 finalRoot, uint32 leafCount) {
        if (!self.initialized) {
            revert TreeNotInitialized();
        }

        if (self.finalized) {
            revert TreeAlreadyFinalized();
        }

        self.finalized = true;

        return (self.root, self.nextIndex);
    }
}
