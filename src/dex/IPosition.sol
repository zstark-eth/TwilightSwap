pragma solidity ^0.8.28;

struct Position{
        uint256 lpAmount;
        address poolAddress;
        uint256 lastTransferTimestemp;
        uint256 tokenId;
        uint256 lockedUntil;
    }
