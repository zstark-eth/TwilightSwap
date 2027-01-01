// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

library LPPortfolioTypes {
    struct Position {
        address pool;
        uint64 weightedDepositTimestamp;
        uint256 lpAmount;
    }
}
