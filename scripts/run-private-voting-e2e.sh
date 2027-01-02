#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CIRCUITS_DIR="$ROOT_DIR/circuits"
TARGET_DIR="$CIRCUITS_DIR/target"

STATE_FILE="$CIRCUITS_DIR/e2e/dao_state.json"
PROVER_FILE="$CIRCUITS_DIR/ProverE2E.toml"

FIXTURE_DIR="$CIRCUITS_DIR/e2e/real_governance_e2e_proof"
GENERATED_PROOF_DIR="$TARGET_DIR/real_governance_e2e_proof"
VK_DIR="$TARGET_DIR/e2e_evm_zk_vk"

VERIFIER_FILE="$ROOT_DIR/src/zk/PrivateVotingMembershipVerifier.sol"

log() {
    printf '\n==> %s\n' "$1"
}

fail() {
    printf '\nERROR: %s\n' "$1" >&2
    exit 1
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

require_file() {
    [[ -f "$1" ]] || fail "Required file not found: $1"
}

cd "$ROOT_DIR"

log "Checking dependencies"

for tool in forge python3 nargo bb od tr sed wc cp mkdir rm cmp; do
    require_command "$tool"
done

log "Checking project files"

require_file "$ROOT_DIR/foundry.toml"
require_file "$ROOT_DIR/test/core/GovernanceCore.t.sol"
require_file "$ROOT_DIR/circuits/scripts/generate_e2e_ciphertext.py"
require_file "$ROOT_DIR/circuits/Prover.toml"
require_file "$CIRCUITS_DIR/Nargo.toml"
require_file "$VERIFIER_FILE"

mkdir -p "$FIXTURE_DIR"
mkdir -p "$TARGET_DIR"

log "Reading expected VK hash from Solidity verifier"

EXPECTED_VK_HASH="$(
    sed -nE \
        's/.*VK_HASH[[:space:]]*=[[:space:]]*0x([0-9a-fA-F]{64}).*/\1/p' \
        "$VERIFIER_FILE" \
        | sed -n '1p' \
        | tr '[:upper:]' '[:lower:]'
)"

[[ "$EXPECTED_VK_HASH" =~ ^[0-9a-f]{64}$ ]] \
    || fail "Could not extract a valid 32-byte VK_HASH from Solidity verifier."

printf 'Expected VK hash: %s\n' "$EXPECTED_VK_HASH"

log "Removing previous generated state and E2E build artifacts"

rm -f "$STATE_FILE"
rm -f "$TARGET_DIR/e2e_membership_witness.gz"
rm -rf "$VK_DIR"
rm -rf "$GENERATED_PROOF_DIR"

log "Exporting real GovernanceCore state"

forge test \
    --match-test testExportRealGovernancePrivateVotingState \
    -vv

require_file "$STATE_FILE"

log "Generating ProverE2E.toml"

python3 circuits/scripts/generate_e2e_ciphertext.py \
    circuits/Prover.toml \
    --dao-state circuits/e2e/dao_state.json \
    --output circuits/ProverE2E.toml

require_file "$PROVER_FILE"

log "Compiling Noir circuit and generating witness"

cd "$CIRCUITS_DIR"

nargo compile

nargo execute \
    --prover-name ProverE2E \
    e2e_membership_witness

require_file "$TARGET_DIR/twilight_private_voting.json"
require_file "$TARGET_DIR/e2e_membership_witness.gz"

log "Generating fresh EVM verification key"

mkdir -p "$VK_DIR"

bb write_vk \
    -b target/twilight_private_voting.json \
    -o target/e2e_evm_zk_vk \
    -t evm

require_file "$VK_DIR/vk"
require_file "$VK_DIR/vk_hash"

log "Verifying EVM verification key hash"

ACTUAL_VK_HASH="$(
    od -An -v -tx1 "$VK_DIR/vk_hash" \
        | tr -d '[:space:]'
)"

[[ "$ACTUAL_VK_HASH" =~ ^[0-9a-f]{64}$ ]] \
    || fail "Generated VK hash is not exactly 32 bytes."

printf 'Expected VK hash: %s\n' "$EXPECTED_VK_HASH"
printf 'Actual VK hash:   %s\n' "$ACTUAL_VK_HASH"

[[ "$ACTUAL_VK_HASH" == "$EXPECTED_VK_HASH" ]] \
    || fail "Generated EVM VK does not match the Solidity verifier."

log "VK hash matches Solidity verifier"

log "Generating and locally verifying EVM proof"

mkdir -p "$GENERATED_PROOF_DIR"

bb prove \
    -b target/twilight_private_voting.json \
    -w target/e2e_membership_witness.gz \
    -k target/e2e_evm_zk_vk/vk \
    -o target/real_governance_e2e_proof \
    -t evm \
    --verify

require_file "$GENERATED_PROOF_DIR/proof"
require_file "$GENERATED_PROOF_DIR/public_inputs"

PROOF_SIZE="$(wc -c < "$GENERATED_PROOF_DIR/proof")"
PUBLIC_INPUTS_SIZE="$(wc -c < "$GENERATED_PROOF_DIR/public_inputs")"

(( PROOF_SIZE > 0 )) || fail "Generated proof is empty."
(( PUBLIC_INPUTS_SIZE == 1696 )) \
    || fail "Expected 1696 bytes of public inputs, got $PUBLIC_INPUTS_SIZE."

printf 'Proof size:         %s bytes\n' "$PROOF_SIZE"
printf 'Public inputs size: %s bytes\n' "$PUBLIC_INPUTS_SIZE"

log "Updating tracked E2E proof fixture"

cd "$ROOT_DIR"

cp "$GENERATED_PROOF_DIR/proof" \
    "$FIXTURE_DIR/proof"

cp "$GENERATED_PROOF_DIR/public_inputs" \
    "$FIXTURE_DIR/public_inputs"

cmp "$GENERATED_PROOF_DIR/proof" "$FIXTURE_DIR/proof"
cmp "$GENERATED_PROOF_DIR/public_inputs" "$FIXTURE_DIR/public_inputs"

log "Running real GovernanceCore private voting E2E test"

forge test \
    --match-test testRealGovernanceCoreAcceptsGeneratedPrivateVote \
    -vv

log "Running full Foundry regression"

forge test

log "All private voting E2E pipeline steps completed successfully"

printf '\n'
printf 'VK hash verified.\n'
printf 'Proof generated and locally verified.\n'
printf 'Tracked proof fixture updated.\n'
printf 'Real GovernanceCore E2E test passed.\n'
printf 'Full Foundry regression passed.\n'
