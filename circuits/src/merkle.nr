/// TwilightSwap Poseidon2 hashing primitives.
///
/// Field: BN254 scalar field.
/// State width: 4.
/// Rate: 3.
/// Full rounds: 8.
/// Partial rounds: 56.
///
/// H3(domain, a, b) is exactly equivalent to the
/// Solidity poseidon2-evm hash_3(domain, a, b).

pub fn poseidon2_hash3(domain: Field, a: Field, b: Field) -> Field {
    // hash_3 initializes its capacity lane with 3 * 2^64.
    let capacity: Field = 55340232221128654848;

    let state = std::hash::poseidon2_permutation([domain, a, b, capacity]);

    state[0]
}

/// Domain 1: secret commitment.
pub fn create_secret_commitment(member_secret: Field, nullifier_secret: Field) -> Field {
    poseidon2_hash3(1, member_secret, nullifier_secret)
}

/// Domain 2: proposal-specific member commitment.
pub fn create_member_commitment(secret_commitment: Field, context: Field) -> Field {
    poseidon2_hash3(2, secret_commitment, context)
}

/// Domain 3: proposal-specific nullifier.
pub fn create_nullifier(nullifier_secret: Field, context: Field) -> Field {
    poseidon2_hash3(3, nullifier_secret, context)
}

/// Domain 4: Merkle leaf.
pub fn create_member_leaf(member_commitment: Field, voting_weight: Field) -> Field {
    poseidon2_hash3(4, member_commitment, voting_weight)
}

/// Domain 5: ordered Merkle parent.
pub fn create_merkle_node(left: Field, right: Field) -> Field {
    poseidon2_hash3(5, left, right)
}

/// Domain 6: canonical empty leaf.
pub fn create_empty_leaf() -> Field {
    poseidon2_hash3(6, 0, 0)
}

// ---------------------------------------------------------------------
// Known-answer tests
// ---------------------------------------------------------------------

#[test]
fn test_poseidon2_permutation_known_vector() {
    let state = std::hash::poseidon2_permutation([0, 1, 2, 3]);

    assert(state[0] == 0x01BD538C2EE014ED5141B29E9AE240BF8DB3FE5B9A38629A9647CF8D76C01737);
}

#[test]
fn test_poseidon2_hash3_matches_solidity_reference() {
    // Independent Solidity reference vector:
    // hash_3(0, 0, 0).
    assert(
        poseidon2_hash3(0, 0, 0)
            == 0x2a5de47ed300af27b706aaa14762fc468f5cfc16cd8116eb6b09b0f2643ca2b9,
    );
}

#[test]
fn test_hash_domains_are_separated() {
    let secret_hash = poseidon2_hash3(1, 0, 0);
    let member_hash = poseidon2_hash3(2, 0, 0);
    let nullifier_hash = poseidon2_hash3(3, 0, 0);

    assert(secret_hash != member_hash);
    assert(secret_hash != nullifier_hash);
    assert(member_hash != nullifier_hash);
}

#[test]
fn test_merkle_node_is_ordered() {
    let first = create_merkle_node(10, 20);
    let second = create_merkle_node(20, 10);

    assert(first != second);
}
