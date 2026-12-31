mod merkle;

fn main(secret: Field, public_square: pub Field) {
    assert(secret * secret == public_square);
}

#[test]
fn test_valid_private_witness() {
    main(7, 49);
}

#[test(should_fail)]
fn test_invalid_private_witness() {
    main(7, 48);
}
