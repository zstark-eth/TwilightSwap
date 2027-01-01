// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {GovernanceCore} from "../../src/core/GovernanceCore.sol";

/// @dev Test-only executor. Do not deploy this contract in production.
contract MockGovernanceExecutor {
    function updateParameters(
        GovernanceCore governance,
        uint256 minProposerValue,
        uint64 minParticipationAge,
        uint32 minSupporters,
        uint256 minimumSupporterValue
    ) external {
        governance.updateGovernanceParameters(
            minProposerValue, minParticipationAge, minSupporters, minimumSupporterValue
        );
    }
}
