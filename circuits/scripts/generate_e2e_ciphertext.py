import argparse
import json
import tomllib
from pathlib import Path

FIELD_MODULUS = (
    21888242871839275222246405745257275088548364400416034343698204186575808495617
)

CURVE_ORDER = (
    21888242871839275222246405745257275088696311157297823662689037894645226208583
)

CURVE_B = -17

GENERATOR = (
    1,
    17631683881184975370165255887551781615748388533673675138860,
)

TEST_ENCRYPTION_SECRET = 123

CHANNEL_NAMES = (
    "for_ciphertext",
    "against_ciphertext",
    "attack_ciphertext",
)

INPUT_ARRAY_NAMES = (
    "merkle_siblings",
    "path_indices",
    "randomness_for",
    "randomness_against",
    "randomness_attack",
)


def parse_integer(value):
    if isinstance(value, bool):
        raise TypeError("Boolean is not a valid integer input.")

    if isinstance(value, int):
        return value

    if isinstance(value, str):
        return int(value, 0)

    raise TypeError(f"Unsupported integer input: {type(value).__name__}")


def point_add(left, right):
    if left is None:
        return right

    if right is None:
        return left

    x1, y1 = left
    x2, y2 = right

    if x1 == x2 and (y1 + y2) % FIELD_MODULUS == 0:
        return None

    if left == right:
        if y1 == 0:
            return None

        denominator = (2 * y1) % FIELD_MODULUS
        slope = (
            3 * x1 * x1
            * pow(denominator, -1, FIELD_MODULUS)
        ) % FIELD_MODULUS
    else:
        denominator = (x2 - x1) % FIELD_MODULUS
        slope = (
            (y2 - y1)
            * pow(denominator, -1, FIELD_MODULUS)
        ) % FIELD_MODULUS

    x3 = (slope * slope - x1 - x2) % FIELD_MODULUS
    y3 = (slope * (x1 - x3) - y1) % FIELD_MODULUS

    return x3, y3


def point_mul(scalar, point):
    scalar %= CURVE_ORDER

    result = None
    addend = point

    while scalar:
        if scalar & 1:
            result = point_add(result, addend)

        addend = point_add(addend, addend)
        scalar >>= 1

    return result


def is_valid_point(point):
    if point is None:
        return False

    x, y = point

    if not (0 <= x < FIELD_MODULUS):
        return False

    if not (0 <= y < FIELD_MODULUS):
        return False

    return (
        y * y - x * x * x - CURVE_B
    ) % FIELD_MODULUS == 0


def encrypt_component(public_key, message, randomness):
    if randomness == 0 or randomness >= CURVE_ORDER:
        raise ValueError("Invalid ElGamal randomness.")

    ephemeral = point_mul(randomness, GENERATOR)
    shared_secret = point_mul(randomness, public_key)
    message_point = point_mul(message, GENERATOR)

    encrypted_message = point_add(message_point, shared_secret)

    if ephemeral is None or encrypted_message is None:
        raise ValueError("Unexpected point at infinity.")

    return [
        ephemeral[0],
        ephemeral[1],
        encrypted_message[0],
        encrypted_message[1],
    ]


def split_weight(weight):
    if weight <= 0 or weight >= 2**128:
        raise ValueError("Voting weight must fit uint128 and be nonzero.")

    mask = 2**32 - 1

    return [
        (weight >> (32 * index)) & mask
        for index in range(4)
    ]


def generate_ciphertexts(data):
    key_x = parse_integer(data["encryption_key_x"])
    key_y = parse_integer(data["encryption_key_y"])

    public_key = (key_x, key_y)

    if not is_valid_point(public_key):
        raise ValueError("Election public key is not a valid Grumpkin point.")

    expected_key = point_mul(TEST_ENCRYPTION_SECRET, GENERATOR)

    if public_key != expected_key:
        raise ValueError("Election public key differs from the test fixture key.")

    weight = parse_integer(data["voting_weight"])
    vote_choice = parse_integer(data["vote_choice"])

    if vote_choice not in (0, 1, 2):
        raise ValueError("Invalid vote choice.")

    limbs = split_weight(weight)

    randomizers = [
        data["randomness_for"],
        data["randomness_against"],
        data["randomness_attack"],
    ]

    ciphertexts = {
        "for_ciphertext": [],
        "against_ciphertext": [],
        "attack_ciphertext": [],
    }

    for channel_index, channel_name in enumerate(CHANNEL_NAMES):
        randomness = randomizers[channel_index]

        if len(randomness) != 4:
            raise ValueError(f"{channel_name}: expected four randomizers.")

        for limb_index in range(4):
            message = (
                limbs[limb_index]
                if vote_choice == channel_index
                else 0
            )

            coordinates = encrypt_component(
                public_key,
                message,
                parse_integer(randomness[limb_index]),
            )

            ciphertexts[channel_name].extend(coordinates)

    return ciphertexts


def check_fixture(data, generated):
    for name in CHANNEL_NAMES:
        if name not in data:
            raise ValueError(f"Missing fixture array: {name}")

        expected = [parse_integer(value) for value in data[name]]
        actual = generated[name]

        if expected != actual:
            for index, (left, right) in enumerate(zip(expected, actual)):
                if left != right:
                    raise ValueError(
                        f"{name}[{index}] mismatch: "
                        f"expected {hex(left)}, got {hex(right)}"
                    )

            raise ValueError(f"{name}: array length mismatch.")

        print(f"{name}: MATCH ({len(actual)} coordinates)")


def toml_value(value):
    if isinstance(value, bool):
        return "true" if value else "false"

    if isinstance(value, int):
        if value > 2**63 - 1:
            return json.dumps(hex(value))
        return str(value)

    if isinstance(value, str):
        return json.dumps(value)

    if isinstance(value, list):
        return "[" + ", ".join(toml_value(item) for item in value) + "]"

    raise TypeError(f"Unsupported TOML value: {type(value).__name__}")


def write_prover_file(data, generated, output_path):
    result = dict(data)
    result.update(generated)

    preferred_order = [
        "merkle_root",
        "context",
        "nullifier",
        "encryption_key_x",
        "encryption_key_y",
        "for_ciphertext",
        "against_ciphertext",
        "attack_ciphertext",
        "member_secret",
        "nullifier_secret",
        "voting_weight",
        "merkle_siblings",
        "path_indices",
        "vote_choice",
        "randomness_for",
        "randomness_against",
        "randomness_attack",
    ]

    lines = []

    for name in preferred_order:
        if name in result:
            lines.append(f"{name} = {toml_value(result[name])}")

    output_path.write_text("\n".join(lines) + "\n")
    print(f"Generated {output_path}")


def main():
    parser = argparse.ArgumentParser()

    parser.add_argument(
        "input",
        nargs="?",
        default="Prover.toml",
    )

    parser.add_argument(
        "--check",
        action="store_true",
    )

    parser.add_argument(
        "--output",
        default="ProverE2E.toml",
    )

    parser.add_argument(
        "--dao-state",
        type=Path,
        help="JSON exported from the real GovernanceCore test.",
    )

    args = parser.parse_args()

    input_path = Path(args.input)

    with input_path.open("rb") as file:
        data = tomllib.load(file)

    if args.dao_state is not None:
        state = json.loads(args.dao_state.read_text())

        required_fields = (
            "merkle_root",
            "context",
            "nullifier",
            "encryption_key_x",
            "encryption_key_y",
            "voting_weight",
        )

        for name in required_fields:
            if name not in state:
                raise ValueError(f"DAO state is missing {name}.")

            value = parse_integer(state[name])

            if value < 0:
                raise ValueError(f"DAO state contains negative {name}.")

            data[name] = hex(value)

        if parse_integer(data["member_secret"]) != 7:
            raise ValueError("Unexpected member_secret in base fixture.")

        if parse_integer(data["nullifier_secret"]) != 11:
            raise ValueError("Unexpected nullifier_secret in base fixture.")

        if parse_integer(data["vote_choice"]) != 0:
            raise ValueError("E2E base fixture must use FOR vote choice.")

        if any(data["path_indices"]):
            raise ValueError("E2E fixture expects a first-leaf path.")

        if len(data["merkle_siblings"]) != 10:
            raise ValueError("E2E fixture must contain ten Merkle siblings.")

        print("Loaded real GovernanceCore state:")
        print(f"  Proposal ID: {state['proposal_id']}")
        print(f"  Merkle root: {data['merkle_root']}")
        print(f"  Context: {data['context']}")
        print(f"  Voting weight: {data['voting_weight']}")

    generated = generate_ciphertexts(data)

    if args.check:
        check_fixture(data, generated)
        print("Grumpkin ElGamal fixture verification successful.")
        return

    write_prover_file(
        data,
        generated,
        Path(args.output),
    )


if __name__ == "__main__":
    main()
