// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface IMockPoolIdentity {
    function token0() external view returns (address);
    function token1() external view returns (address);
}

contract MockLPToken is ERC20 {
    address public immutable token0;
    address public immutable token1;

    uint112 private _reserve0;
    uint112 private _reserve1;
    uint32 private _blockTimestampLast;

    constructor(address token0_, address token1_) ERC20("Mock LP Token", "MLP") {
        require(token0_ != address(0), "Invalid token0");
        require(token1_ != address(0), "Invalid token1");
        require(token0_ != token1_, "Identical tokens");

        token0 = token0_;
        token1 = token1_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setReserves(uint112 reserve0_, uint112 reserve1_) external {
        _reserve0 = reserve0_;
        _reserve1 = reserve1_;
        _blockTimestampLast = uint32(block.timestamp);
    }

    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast) {
        return (_reserve0, _reserve1, _blockTimestampLast);
    }
}

contract MockLPFactory {
    mapping(address tokenA => mapping(address tokenB => address pair)) private _pairs;

    mapping(address pool => bool registered) public isRegisteredPool;

    error InvalidPool();
    error InvalidTokens();
    error PoolAlreadyRegistered(address pool);
    error PairAlreadyRegistered(address token0, address token1);

    event PoolRegistered(address indexed pool, address indexed token0, address indexed token1);

    function registerPool(address pool) external {
        if (pool == address(0) || pool.code.length == 0) {
            revert InvalidPool();
        }

        if (isRegisteredPool[pool]) {
            revert PoolAlreadyRegistered(pool);
        }

        address token0_ = IMockPoolIdentity(pool).token0();
        address token1_ = IMockPoolIdentity(pool).token1();

        if (token0_ == address(0) || token1_ == address(0) || token0_ == token1_) {
            revert InvalidTokens();
        }

        if (_pairs[token0_][token1_] != address(0)) {
            revert PairAlreadyRegistered(token0_, token1_);
        }

        _pairs[token0_][token1_] = pool;
        _pairs[token1_][token0_] = pool;

        isRegisteredPool[pool] = true;

        emit PoolRegistered(pool, token0_, token1_);
    }

    function getPair(address tokenA, address tokenB) external view returns (address) {
        return _pairs[tokenA][tokenB];
    }
}
