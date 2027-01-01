mod merkle;

use std::embedded_curve_ops::{
    EmbeddedCurvePoint,
    EmbeddedCurveScalar,
    embedded_curve_add,
    fixed_base_scalar_mul,
    multi_scalar_mul,
};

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

    for_r_x: pub Field,
    for_r_y: pub Field,
    for_s_x: pub Field,
    for_s_y: pub Field,

    against_r_x: pub Field,
    against_r_y: pub Field,
    against_s_x: pub Field,
    against_s_y: pub Field,

    attack_r_x: pub Field,
    attack_r_y: pub Field,
    attack_s_x: pub Field,
    attack_s_y: pub Field,

    member_secret: Field,
    nullifier_secret: Field,
    voting_weight: Field,
    merkle_siblings: [Field; 10],
    path_indices: [bool; 10],

    vote_choice: Field,
    randomness_for: Field,
    randomness_against: Field,
    randomness_attack: Field,
) {
    assert(member_secret != 0);
    assert(nullifier_secret != 0);
    assert(voting_weight != 0);
    assert(
        (vote_choice == 0) |
        (vote_choice == 1) |
        (vote_choice == 2)
    );

    assert((encryption_key_x != 0) | (encryption_key_y != 0));

    let secret_commitment =
        merkle::create_secret_commitment(member_secret, nullifier_secret);

    let member_commitment =
        merkle::create_member_commitment(secret_commitment, context);

    let expected_nullifier =
        merkle::create_nullifier(nullifier_secret, context);

    let leaf =
        merkle::create_member_leaf(member_commitment, voting_weight);

    let computed_root =
        merkle::compute_merkle_root(leaf, merkle_siblings, path_indices);

    assert(expected_nullifier == nullifier);
    assert(computed_root == merkle_root);

    let public_key = EmbeddedCurvePoint {
        x: encryption_key_x,
        y: encryption_key_y,
    };

    let for_message = if vote_choice == 0 {
        voting_weight
    } else {
        0
    };

    let against_message = if vote_choice == 1 {
        voting_weight
    } else {
        0
    };

    let attack_message = if vote_choice == 2 {
        voting_weight
    } else {
        0
    };

    let (expected_for_r, expected_for_s) =
        encrypt_component(public_key, for_message, randomness_for);

    let (expected_against_r, expected_against_s) =
        encrypt_component(public_key, against_message, randomness_against);

    let (expected_attack_r, expected_attack_s) =
        encrypt_component(public_key, attack_message, randomness_attack);

    assert(expected_for_r.x == for_r_x);
    assert(expected_for_r.y == for_r_y);
    assert(expected_for_s.x == for_s_x);
    assert(expected_for_s.y == for_s_y);

    assert(expected_against_r.x == against_r_x);
    assert(expected_against_r.y == against_r_y);
    assert(expected_against_s.x == against_s_x);
    assert(expected_against_s.y == against_s_y);

    assert(expected_attack_r.x == attack_r_x);
    assert(expected_attack_r.y == attack_r_y);
    assert(expected_attack_s.x == attack_s_x);
    assert(expected_attack_s.y == attack_s_y);
}

fn run_valid_fixture(vote_choice: Field, mixed_path: bool) {
    let member_secret: Field = 7;
    let nullifier_secret: Field = 11;
    let voting_weight: Field = 22;
    let context: Field = 33;

    let encryption_secret: Field = 123;
    let encryption_randomness_for: Field = 456;
    let encryption_randomness_against: Field = 789;
    let encryption_randomness_attack: Field = 101112;

    let encryption_key = fixed_base_scalar_mul(
        EmbeddedCurveScalar::from_field(encryption_secret)
    );

    let secret_commitment =
        merkle::create_secret_commitment(member_secret, nullifier_secret);

    let member_commitment =
        merkle::create_member_commitment(secret_commitment, context);

    let nullifier =
        merkle::create_nullifier(nullifier_secret, context);

    let leaf =
        merkle::create_member_leaf(member_commitment, voting_weight);

    let mut siblings: [Field; 10] = [0; 10];
    let mut directions: [bool; 10] = [false; 10];

    if mixed_path {
        siblings = [
            101, 102, 103, 104, 105,
            106, 107, 108, 109, 110
        ];

        directions = [
            true, false, true, false, false,
            true, false, true, false, true
        ];
    } else {
        let zeroes = merkle::compute_empty_subtree_hashes();

        for level in 0..10 {
            siblings[level] = zeroes[level];
        }
    }

    let root = merkle::compute_merkle_root(leaf, siblings, directions);

    let for_message = if vote_choice == 0 { voting_weight } else { 0 };
    let against_message = if vote_choice == 1 { voting_weight } else { 0 };
    let attack_message = if vote_choice == 2 { voting_weight } else { 0 };

    let (for_r, for_s) = encrypt_component(
        encryption_key,
        for_message,
        encryption_randomness_for,
    );

    let (against_r, against_s) = encrypt_component(
        encryption_key,
        against_message,
        encryption_randomness_against,
    );

    let (attack_r, attack_s) = encrypt_component(
        encryption_key,
        attack_message,
        encryption_randomness_attack,
    );

    println("merkle_root");
    println(root);
    println("context");
    println(context);
    println("nullifier");
    println(nullifier);

    println("encryption_key_x");
    println(encryption_key.x);
    println("encryption_key_y");
    println(encryption_key.y);

    println("for_ciphertext");
    println([for_r.x, for_r.y, for_s.x, for_s.y]);
    println("against_ciphertext");
    println([against_r.x, against_r.y, against_s.x, against_s.y]);
    println("attack_ciphertext");
    println([attack_r.x, attack_r.y, attack_s.x, attack_s.y]);

    println("member_secret");
    println(member_secret);
    println("nullifier_secret");
    println(nullifier_secret);
    println("voting_weight");
    println(voting_weight);
    println("merkle_siblings");
    println(siblings);
    println("path_indices");
    println(directions);
    println("vote_choice");
    println(vote_choice);
    println("randomness_for");
    println(encryption_randomness_for);
    println("randomness_against");
    println(encryption_randomness_against);
    println("randomness_attack");
    println(encryption_randomness_attack);

    main(
        root,
        context,
        nullifier,
        encryption_key.x,
        encryption_key.y,
        for_r.x,
        for_r.y,
        for_s.x,
        for_s.y,
        against_r.x,
        against_r.y,
        against_s.x,
        against_s.y,
        attack_r.x,
        attack_r.y,
        attack_s.x,
        attack_s.y,
        member_secret,
        nullifier_secret,
        voting_weight,
        siblings,
        directions,
        vote_choice,
        encryption_randomness_for,
        encryption_randomness_against,
        encryption_randomness_attack,
    );
}

#[test]
fn test_accepts_for_vote() {
    run_valid_fixture(0, false);
}

#[test]
fn test_accepts_against_vote() {
    run_valid_fixture(1, false);
}

#[test]
fn test_accepts_attack_vote() {
    run_valid_fixture(2, false);
}

#[test]
fn test_accepts_mixed_merkle_path() {
    run_valid_fixture(1, true);
}

#[test(should_fail)]
fn test_rejects_invalid_vote_choice() {
    run_valid_fixture(3, false);
}
