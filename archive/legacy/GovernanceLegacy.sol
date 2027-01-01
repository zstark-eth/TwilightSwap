// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
// import "./Factory.sol";
// import "./Router.sol";
// import "./IPosition.sol";

interface AggregatorV3Interface {
    function latestRoundData() external view returns (
        uint80 roundId,
        int256 answer, // price will be here
        uint256 startedAt,
        uint256 updatedAt,
        uint80 answeredInRound
    );
}

interface IPool {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function totalSupply() external view returns (uint256);
    function token0() external view returns (address);
    function token1() external view returns (address);
}

interface IFactory{
    function getPair(address tokenA, address tokenB) external view returns (address);
    function createPair(address tokenA, address tokenB) external returns (address);
}

interface IRouter{
}

interface ILPNFT{
    function getPosition(uint256 _id) external view returns (Position memory);

}

struct Proposal {
    address proposer;
    uint256 nftIdUsed;        
    uint256 stage;            // 0: PreDAO, 1: MainDAO, 2: UnderReview (Attack)
    uint256 snapshotPrice;    
    uint256 startTime;
    uint256 endTime;
    uint256 votesFor;
    uint256 votesAgainst;
    uint256 votesAttack;      
    bool executed;
}

contract Governance is ReentrancyGuard, Router {
    using SafeERC20 for IERC20;
    address public immutable WETH;
    uint256 constant MIN_NFT_VALUE  = 10_000 * 1e18;
    uint8 constant VOTERS_THRESHOLD = 20;
    uint64 constant PRE_DAO_DURATION = 1 days;
    uint64 constant MAIN_DAO_DELAY = 3 days;
    uint256 public constant MAX_POOLS = 20;
    address public constant usdt = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address public constant usdc = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address public constant dai  = 0x6B175474E89094C44Da98b954EedeAC495271d0F;

    AggregatorV3Interface internal priceFeed;
    mapping(address => bool) public whitelistedPools;
    mapping(address => mapping(address => uint256)) public userPoolBalances;
    mapping(uint256 => Proposal) public proposals;
    mapping(address => bool) public hasVoted;
    mapping(address => bool) public isTrustedStable;

    uint256 public proposalCount;
    address[] public whitelistedPoolList;
    IFactory public factory;
    IRouter public router;
    ILPNFT public lpnft;


    constructor(address _priceFeed, address _weth, address _factory, address _router, address _lpnft) {
        // address aggregator ETH/USD
        priceFeed = AggregatorV3Interface(_priceFeed);
        WETH = _weth;

        // usdt, usdc, dai

        isTrustedStable[usdt] = true;
        isTrustedStable[usdc] = true;
        isTrustedStable[dai] = true;

        factory = IFactory(_factory);
        router = IRouter(_router);
        lpnft = ILPNFT(_lpnft);
        address pool1 = factory.createPair(WETH, usdt);
        address pool2 = factory.createPair(WETH, usdc);
        address pool3 = factory.createPair(WETH, dai);

        whitelistedPoolList.push(pool1);
        whitelistedPoolList.push(pool2);
        whitelistedPoolList.push(pool3);

        whitelistedPools[pool1] = true;
        whitelistedPools[pool2] = true;
        whitelistedPools[pool3] = true;

    }

    function sqrt(uint256 y) internal pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint x = y / 2 + 1;
            while (x < z) {
                z = x;
                x = (y / x + x) / 2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }

    function _getNFTQuote(uint256 id) public returns (uint256 z){
       Position memory pos = router.getPosition(id);

       uint256 lpAmount = pos.lpAmount;
       address poolAddress = pos.poolAddress;
       (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast) = poolAddress.getReserves();

       (,uint256 ethPrice,,,) = priceFeed.latestRoundData();
    }

    function createProporsol() public {

    }


}