mod merkle;

use std::embedded_curve_ops::{
    embedded_curve_add, EmbeddedCurvePoint, EmbeddedCurveScalar, fixed_base_scalar_mul,
    multi_scalar_mul,
};

fn split_voting_weight(voting_weight: Field) -> [Field; 4] {
    let weight_integer = voting_weight as u128;

    assert((weight_integer as Field) == voting_weight);

    let base: u128 = 4_294_967_296;
    let base_squared = base * base;
    let base_cubed = base_squared * base;

    [
        (weight_integer % base) as Field,
        ((weight_integer / base) % base) as Field,
        ((weight_integer / base_squared) % base) as Field,
        (weight_integer / base_cubed) as Field,
    ]
}

fn encrypt_component(
    public_key: EmbeddedCurvePoint,
    message: Field,
    randomness: Field,
) -> (EmbeddedCurvePoint, EmbeddedCurvePoint) {
    assert(randomness != 0);

    let randomness_scalar = EmbeddedCurveScalar::from_field(randomness);
    let message_scalar = EmbeddedCurveScalar::from_field(message);

    let ephemeral = fixed_base_scalar_mul(randomness_scalar);
    let shared_secret = multi_scalar_mul([public_key], [randomness_scalar]);
    let message_point = fixed_base_scalar_mul(message_scalar);

    let encrypted_message = embedded_curve_add(message_point, shared_secret);

    (ephemeral, encrypted_message)
}

fn main(
    merkle_root: pub Field,
    context: pub Field,
    nullifier: pub Field,
    encryption_key_x: pub Field,
    encryption_key_y: pub Field,
    for_ciphertext: pub [Field; 16],
    against_ciphertext: pub [Field; 16],
    attack_ciphertext: pub [Field; 16],
    member_secret: Field,
    nullifier_secret: Field,
    voting_weight: Field,
    merkle_siblings: [Field; 10],
    path_indices: [bool; 10],
    vote_choice: Field,
    randomness_for: [Field; 4],
    randomness_against: [Field; 4],
    randomness_attack: [Field; 4],
) {
    assert(member_secret != 0);
    assert(nullifier_secret != 0);
    assert(voting_weight != 0);

    assert((vote_choice == 0) | (vote_choice == 1) | (vote_choice == 2));

    assert((encryption_key_x != 0) | (encryption_key_y != 0));

    let secret_commitment = merkle::create_secret_commitment(member_secret, nullifier_secret);

    let member_commitment = merkle::create_member_commitment(secret_commitment, context);

    let expected_nullifier = merkle::create_nullifier(nullifier_secret, context);

    let leaf = merkle::create_member_leaf(member_commitment, voting_weight);

    let computed_root = merkle::compute_merkle_root(leaf, merkle_siblings, path_indices);

    assert(expected_nullifier == nullifier);
    assert(computed_root == merkle_root);

    let public_key = EmbeddedCurvePoint { x: encryption_key_x, y: encryption_key_y };

    let weight_limbs = split_voting_weight(voting_weight);

    for limb in 0..4 {
        let for_message = if vote_choice == 0 {
            weight_limbs[limb]
        } else {
            0
        };

        let against_message = if vote_choice == 1 {
            weight_limbs[limb]
        } else {
            0
        };

        let attack_message = if vote_choice == 2 {
            weight_limbs[limb]
        } else {
            0
        };

        let (for_r, for_s) = encrypt_component(public_key, for_message, randomness_for[limb]);

        let (against_r, against_s) =
            encrypt_component(public_key, against_message, randomness_against[limb]);

        let (attack_r, attack_s) =
            encrypt_component(public_key, attack_message, randomness_attack[limb]);

        let offset = limb * 4;

        assert(for_r.x == for_ciphertext[offset]);
        assert(for_r.y == for_ciphertext[offset + 1]);
        assert(for_s.x == for_ciphertext[offset + 2]);
        assert(for_s.y == for_ciphertext[offset + 3]);

        assert(against_r.x == against_ciphertext[offset]);
        assert(against_r.y == against_ciphertext[offset + 1]);
        assert(against_s.x == against_ciphertext[offset + 2]);
        assert(against_s.y == against_ciphertext[offset + 3]);

        assert(attack_r.x == attack_ciphertext[offset]);
        assert(attack_r.y == attack_ciphertext[offset + 1]);
        assert(attack_s.x == attack_ciphertext[offset + 2]);
        assert(attack_s.y == attack_ciphertext[offset + 3]);
    }
}

fn run_valid_fixture(vote_choice: Field, mixed_path: bool, voting_weight: Field) {
    let member_secret: Field = 7;
    let nullifier_secret: Field = 11;
    let context: Field = 33;

    let encryption_secret: Field = 123;

    let randomness_for: [Field; 4] = [456, 457, 458, 459];
    let randomness_against: [Field; 4] = [789, 790, 791, 792];
    let randomness_attack: [Field; 4] = [101112, 101113, 101114, 101115];

    let encryption_key = fixed_base_scalar_mul(EmbeddedCurveScalar::from_field(encryption_secret));

    let secret_commitment = merkle::create_secret_commitment(member_secret, nullifier_secret);

    let member_commitment = merkle::create_member_commitment(secret_commitment, context);

    let nullifier = merkle::create_nullifier(nullifier_secret, context);

    let leaf = merkle::create_member_leaf(member_commitment, voting_weight);

    let mut siblings: [Field; 10] = [0; 10];
    let mut directions: [bool; 10] = [false; 10];

    if mixed_path {
        siblings = [101, 102, 103, 104, 105, 106, 107, 108, 109, 110];

        directions = [true, false, true, false, false, true, false, true, false, true];
    } else {
        let zeroes = merkle::compute_empty_subtree_hashes();

        for level in 0..10 {
            siblings[level] = zeroes[level];
        }
    }

    let root = merkle::compute_merkle_root(leaf, siblings, directions);
    let weight_limbs = split_voting_weight(voting_weight);

    let mut for_ciphertext: [Field; 16] = [0; 16];
    let mut against_ciphertext: [Field; 16] = [0; 16];
    let mut attack_ciphertext: [Field; 16] = [0; 16];

    for limb in 0..4 {
        let for_message = if vote_choice == 0 {
            weight_limbs[limb]
        } else {
            0
        };

        let against_message = if vote_choice == 1 {
            weight_limbs[limb]
        } else {
            0
        };

        let attack_message = if vote_choice == 2 {
            weight_limbs[limb]
        } else {
            0
        };

        let (for_r, for_s) = encrypt_component(encryption_key, for_message, randomness_for[limb]);

        let (against_r, against_s) =
            encrypt_component(encryption_key, against_message, randomness_against[limb]);

        let (attack_r, attack_s) =
            encrypt_component(encryption_key, attack_message, randomness_attack[limb]);

        let offset = limb * 4;

        for_ciphertext[offset] = for_r.x;
        for_ciphertext[offset + 1] = for_r.y;
        for_ciphertext[offset + 2] = for_s.x;
        for_ciphertext[offset + 3] = for_s.y;

        against_ciphertext[offset] = against_r.x;
        against_ciphertext[offset + 1] = against_r.y;
        against_ciphertext[offset + 2] = against_s.x;
        against_ciphertext[offset + 3] = against_s.y;

        attack_ciphertext[offset] = attack_r.x;
        attack_ciphertext[offset + 1] = attack_r.y;
        attack_ciphertext[offset + 2] = attack_s.x;
        attack_ciphertext[offset + 3] = attack_s.y;
    }

    main(
        root,
        context,
        nullifier,
        encryption_key.x,
        encryption_key.y,
        for_ciphertext,
        against_ciphertext,
        attack_ciphertext,
        member_secret,
        nullifier_secret,
        voting_weight,
        siblings,
        directions,
        vote_choice,
        randomness_for,
        randomness_against,
        randomness_attack,
    );
}

#[test]
fn test_accepts_for_vote() {
    run_valid_fixture(0, false, 22);
}

#[test]
fn test_accepts_against_vote() {
    run_valid_fixture(1, false, 22);
}

#[test]
fn test_accepts_attack_vote() {
    run_valid_fixture(2, false, 22);
}

#[test]
fn test_accepts_mixed_merkle_path() {
    run_valid_fixture(1, true, 22);
}

#[test]
fn test_accepts_for_vote_with_all_weight_limbs_nonzero() {
    let weight: Field = 24197857203266734864716154819477665672;
    let limbs = split_voting_weight(weight);

    assert(limbs[0] == 1432778632);
    assert(limbs[1] == 287454020);
    assert(limbs[2] == 2596069104);
    assert(limbs[3] == 305419896);

    run_valid_fixture(0, false, weight);
}

#[test]
fn test_splits_maximum_u128_weight() {
    let maximum_weight: Field = 340282366920938463463374607431768211455;

    let limbs = split_voting_weight(maximum_weight);

    assert(limbs[0] == 4294967295);
    assert(limbs[1] == 4294967295);
    assert(limbs[2] == 4294967295);
    assert(limbs[3] == 4294967295);
}

#[test]
fn test_splits_and_reconstructs_weight_without_loss() {
    let weight: Field = 123456789012345678901234567890;
    let limbs = split_voting_weight(weight);

    let base: Field = 4294967296;
    let reconstructed =
        limbs[0] + limbs[1] * base + limbs[2] * base * base + limbs[3] * base * base * base;

    assert(reconstructed == weight);
}

#[test(should_fail)]
fn test_rejects_weight_above_u128_range() {
    let weight_above_u128: Field = 340282366920938463463374607431768211456;

    let limbs = split_voting_weight(weight_above_u128);
    assert(limbs[0] == 0);
}

#[test(should_fail)]
fn test_rejects_invalid_vote_choice() {
    run_valid_fixture(3, false, 22);
}
