// SPDX-License-Identifier: MIT
pragma solidity ^0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface IMockPoolIdentity {
    function token0() external view returns (address);
    function token1() external view returns (address);
}

contract MockLPToken is ERC20 {
    address public immutable token0;
    address public immutable token1;

    constructor(address token0_, address token1_) ERC20("Mock LP Token", "MLP") {
        token0 = token0_;
        token1 = token1_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract MockLPFactory {
    mapping(address tokenA => mapping(address tokenB => address pair)) private _pairs;

    function registerPool(address pool) external {
        address token0_ = IMockPoolIdentity(pool).token0();
        address token1_ = IMockPoolIdentity(pool).token1();

        require(token0_ != address(0), "Invalid token0");
        require(token1_ != address(0), "Invalid token1");
        require(token0_ != token1_, "Identical tokens");

        _pairs[token0_][token1_] = pool;
        _pairs[token1_][token0_] = pool;
    }

    function getPair(address tokenA, address tokenB) external view returns (address) {
        return _pairs[tokenA][tokenB];
    }
}
