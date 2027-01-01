// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "./IPosition.sol";

interface IFactory {
    function getPair(address tokenA, address tokenB) external view returns (address);
    function createPair(address tokenA, address tokenB) external returns (address);
}

interface IPool {
    function getReserves() external view returns (uint112, uint112, uint32);
    function mint(address to) external returns (uint256);
    function burn(address to) external returns (uint256, uint256);
    function swap(uint256 amount0Out, uint256 amount1Out, address to) external;
}

interface IWETH {
    function deposit() external payable;
    function transfer(address to, uint256 value) external returns (bool);
    function withdraw(uint256) external;
}

interface ILPNFT {
    function mint(address to, address pool) external;
    function addLP(uint256 tokenId, address poolAddress) external;
    function removeLP(uint256 tokenId, address to, uint256 amount) external;
    function ownerOf(uint256 tokenId) external view returns (address);
    function nftMetadata(uint256 tokenId)
        external
        view
        returns (uint256 lpAmount, address poolAddress, uint256 lastTransferTimestamp, uint256 id);
}

interface IGov {
    function whitelistedPools(address pair) external returns (bool);
}

contract Router {
    using SafeERC20 for IERC20;

    IFactory public factory;
    IWETH public WETH;
    ILPNFT public LPNFT;
    IGov public gov;

    constructor(address _factory, address _WETH, address _LPNFT, address _gov) {
        factory = IFactory(_factory);
        WETH = IWETH(_WETH);
        LPNFT = ILPNFT(_LPNFT);
        gov = IGov(_gov);
    }

    receive() external payable {
        assert(msg.sender == address(WETH));
    }

    // helper: sorts tokens so token0 < token1
    function _sortTokens(address tokenA, address tokenB) internal pure returns (address token0, address token1) {
        require(tokenA != tokenB, "IDENTICAL_ADDRESSES");
        (token0, token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(token0 != address(0), "ZERO_ADDRESS");
    }

    // helper: given amountA and reserves, quote how much B is needed to keep price
    function _quote(uint256 amountA, uint256 reserveA, uint256 reserveB) internal pure returns (uint256) {
        require(amountA > 0, "INSUFFICIENT_AMOUNT");
        require(reserveA > 0 && reserveB > 0, "INSUFFICIENT_LIQUIDITY");
        return (amountA * reserveB) / reserveA;
    }

    function _calculateLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin
    ) internal returns (uint256 amountA, uint256 amountB) {
        address pair = factory.getPair(tokenA, tokenB);
        if (pair == address(0)) {
            pair = factory.createPair(tokenA, tokenB);
        }

        (uint112 reserve0, uint112 reserve1,) = IPool(pair).getReserves();
        (address token0,) = _sortTokens(tokenA, tokenB);

        (uint256 reserveA, uint256 reserveB) =
            tokenA == token0 ? (uint256(reserve0), uint256(reserve1)) : (uint256(reserve1), uint256(reserve0));

        if (reserveA == 0 && reserveB == 0) {
            (amountA, amountB) = (amountADesired, amountBDesired);
        } else {
            uint256 amountBOptimal = _quote(amountADesired, reserveA, reserveB);
            if (amountBOptimal <= amountBDesired) {
                require(amountBOptimal >= amountBMin, "INSUFFICIENT_B_AMOUNT");
                (amountA, amountB) = (amountADesired, amountBOptimal);
            } else {
                uint256 amountAOptimal = _quote(amountBDesired, reserveB, reserveA);
                assert(amountAOptimal <= amountADesired);
                require(amountAOptimal >= amountAMin, "INSUFFICIENT_A_AMOUNT");
                (amountA, amountB) = (amountAOptimal, amountBDesired);
            }
        }
    }

    function _swap(uint256[] memory amounts, address[] calldata path, address _to) internal {
        for (uint256 i; i < path.length - 1; i++) {
            (address input, address output) = (path[i], path[i + 1]);
            (address token0,) = _sortTokens(input, output);
            uint256 amountOut = amounts[i + 1];
            (uint256 amount0Out, uint256 amount1Out) =
                input == token0 ? (uint256(0), amountOut) : (amountOut, uint256(0));

            address pair = factory.getPair(input, output);
            require(pair != address(0), "DEX: PAIR_DOES_NOT_EXIST");
            address recipient;
            if (i < path.length - 2) {
                recipient = factory.getPair(output, path[i + 2]);
                require(recipient != address(0), "DEX: NEXT_PAIR_DOES_NOT_EXIST");
            } else {
                recipient = _to;
            }

            IPool(factory.getPair(input, output)).swap(amount0Out, amount1Out, recipient);
        }
    }

    function getAmountsOut(uint256 amountIn, address[] memory path) public view returns (uint256[] memory amounts) {
        require(path.length >= 2, "INVALID_PATH");
        amounts = new uint256[](path.length);
        amounts[0] = amountIn;

        for (uint256 i; i < path.length - 1; i++) {
            address pair = factory.getPair(path[i], path[i + 1]);
            require(pair != address(0), "PAIR_NOT_FOUND");

            (uint112 reserve0, uint112 reserve1,) = IPool(pair).getReserves();

            (address token0,) = _sortTokens(path[i], path[i + 1]);
            (uint256 reserveIn, uint256 reserveOut) =
                path[i] == token0 ? (uint256(reserve0), uint256(reserve1)) : (uint256(reserve1), uint256(reserve0));

            amounts[i + 1] = getAmountOut(amounts[i], reserveIn, reserveOut);
        }
    }

    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut)
        public
        pure
        returns (uint256 amountOut)
    {
        require(amountIn > 0, "INSUFFICIENT_INPUT_AMOUNT");
        require(reserveIn > 0 && reserveOut > 0, "INSUFFICIENT_LIQUIDITY");

        uint256 amountInWithFee = amountIn * 997;

        uint256 numerator = amountInWithFee * reserveOut;
        uint256 denominator = (reserveIn * 1000) + amountInWithFee;

        amountOut = numerator / denominator;
    }

    function getAmountIn(uint256 amountOut, uint256 reserveIn, uint256 reserveOut)
        public
        pure
        returns (uint256 amountIn)
    {
        require(amountOut > 0, "INSUFFICIENT_OUTPUT_AMOUNT");
        require(reserveIn > 0 && reserveOut > 0, "INSUFFICIENT_LIQUIDITY");
        require(amountOut < reserveOut, "INSUFFICIENT_RESERVE_OUT");

        uint256 numerator = reserveIn * amountOut * 1000;

        uint256 denominator = (reserveOut - amountOut) * 997;

        amountIn = (numerator / denominator) + 1;
    }

    function getAmountsIn(uint256 amountOut, address[] memory path) public view returns (uint256[] memory amounts) {
        require(path.length >= 2, "INVALID_PATH");
        amounts = new uint256[](path.length);

        amounts[amounts.length - 1] = amountOut;

        for (uint256 i = path.length - 1; i > 0; i--) {
            address pair = factory.getPair(path[i - 1], path[i]);
            (uint112 reserve0, uint112 reserve1,) = IPool(pair).getReserves();

            (address token0,) = _sortTokens(path[i - 1], path[i]);
            (uint256 reserveIn, uint256 reserveOut) =
                path[i - 1] == token0 ? (uint256(reserve0), uint256(reserve1)) : (uint256(reserve1), uint256(reserve0));

            amounts[i - 1] = getAmountIn(amounts[i], reserveIn, reserveOut);
        }
    }

    // MAIN: addLiquidity for ERC20 pair (no ETH handling here)
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        require(block.timestamp <= deadline, "EXPIRED");

        (amountA, amountB) = _calculateLiquidity(tokenA, tokenB, amountADesired, amountBDesired, amountAMin, amountBMin);

        address pair = factory.getPair(tokenA, tokenB);

        IERC20(tokenA).safeTransferFrom(msg.sender, pair, amountA);
        IERC20(tokenB).safeTransferFrom(msg.sender, pair, amountB);

        liquidity = IPool(pair).mint(to);
    }

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts) {
        require(block.timestamp <= deadline, "EXPIRED");

        amounts = getAmountsOut(amountIn, path);

        require(amounts[amounts.length - 1] >= amountOutMin, "INSUFFICIENT_OUTPUT_AMOUNT");

        address firstPair = factory.getPair(path[0], path[1]);
        IERC20(path[0]).safeTransferFrom(msg.sender, firstPair, amounts[0]);

        _swap(amounts, path, to);
    }

    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) public returns (uint256 amountA, uint256 amountB) {
        require(block.timestamp <= deadline, "EXPIRED");

        address pair = factory.getPair(tokenA, tokenB);
        require(pair != address(0), "PAIR_NOT_FOUND");

        IERC20(pair).safeTransferFrom(msg.sender, pair, liquidity);

        (uint256 amount0, uint256 amount1) = IPool(pair).burn(to);

        (address token0,) = _sortTokens(tokenA, tokenB);
        (amountA, amountB) = tokenA == token0 ? (amount0, amount1) : (amount1, amount0);

        require(amountA >= amountAMin, "INSUFFICIENT_A_AMOUNT");
        require(amountB >= amountBMin, "INSUFFICIENT_B_AMOUNT");
    }

    function addLiquidityETH(
        address token,
        uint256 amountTokenDesired,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline,
        bool wrap,
        uint256 nftId
    ) external payable returns (uint256 amountToken, uint256 amountETH, uint256 liquidity) {
        require(block.timestamp <= deadline, "EXPIRED");

        (amountToken, amountETH) =
            _calculateLiquidity(token, address(WETH), amountTokenDesired, msg.value, amountTokenMin, amountETHMin);

        address pair = factory.getPair(token, address(WETH));

        IERC20(token).safeTransferFrom(msg.sender, pair, amountToken);

        WETH.deposit{value: amountETH}();

        assert(WETH.transfer(pair, amountETH));

        require(to != address(0), "INVALID_TO");

        if (wrap == true) {
            require(gov.whitelistedPools(pair), "this pair is not in the whitelist for DAO");
            liquidity = IPool(pair).mint(address(this));
            IERC20(pair).transfer(address(LPNFT), liquidity);
            wrapLP(pair, liquidity, nftId, true);
        } else {
            liquidity = IPool(pair).mint(to);
        }

        if (msg.value > amountETH) {
            (bool success,) = msg.sender.call{value: msg.value - amountETH}("");
            require(success, "ETH_TRANSFER_FAILED");
        }
    }

    function removeLiquidityETH(
        address token,
        uint256 liquidity,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline,
        bool fromNFT,
        uint256 nftId
    ) public returns (uint256 amountToken, uint256 amountETH) {
        require(block.timestamp <= deadline, "EXPIRED");
        address pair = factory.getPair(address(WETH), token);
        require(pair != address(0), "PAIR_NOT_FOUND");

        if (fromNFT == true) {
            require(LPNFT.ownerOf(nftId) == msg.sender);
            unWrap(nftId, liquidity, pair);
        } else {
            IERC20(pair).safeTransferFrom(msg.sender, pair, liquidity);
        }
        (amountToken, amountETH) = IPool(pair).burn(address(this));

        require(amountToken >= amountTokenMin, "INSUFFICIENT_A_AMOUNT");
        require(amountETH >= amountETHMin, "INSUFFICIENT_B_AMOUNT");

        IERC20(token).safeTransfer(to, amountToken);
        WETH.withdraw(amountETH);
        (bool success,) = to.call{value: amountETH}("");
        require(success, "ETH_TRANSFER_FAILED");
    }

    function swapExactETHForTokens(uint256 amountOutMin, address[] calldata path, address to, uint256 deadline)
        external
        payable
        returns (uint256[] memory amounts)
    {
        require(path[0] == address(WETH), "INVALID_PATH");

        amounts = getAmountsOut(msg.value, path);
        require(amounts[amounts.length - 1] >= amountOutMin, "INSUFFICIENT_OUTPUT_AMOUNT");

        IWETH(WETH).deposit{value: amounts[0]}();

        address pair = factory.getPair(path[0], path[1]);
        assert(IWETH(WETH).transfer(pair, amounts[0]));

        _swap(amounts, path, to);
    }

    function swapETHForExactTokens(uint256 amountOut, address[] calldata path, address to, uint256 deadline)
        external
        payable
        returns (uint256[] memory amounts)
    {
        require(path[0] == address(WETH), "INVALID_PATH");

        amounts = getAmountsIn(amountOut, path);

        require(amounts[0] <= msg.value, "EXCESSIVE_INPUT_AMOUNT");

        IWETH(WETH).deposit{value: amounts[0]}();

        address pair = factory.getPair(path[0], path[1]);
        assert(IWETH(WETH).transfer(pair, amounts[0]));

        _swap(amounts, path, to);

        if (msg.value > amounts[0]) {
            (bool success,) = msg.sender.call{value: msg.value - amounts[0]}("");
            require(success, "ETH_TRANSFER_FAILED");
        }
    }

    function swapExactTokensForETH(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts) {
        require(path[path.length - 1] == address(WETH), "INVALID_PATH");
        amounts = getAmountsOut(amountIn, path);
        require(amounts[amounts.length - 1] >= amountOutMin, "INSUFFICIENT_OUTPUT_AMOUNT");

        IERC20(path[0]).safeTransferFrom(msg.sender, factory.getPair(path[0], path[1]), amounts[0]);

        _swap(amounts, path, address(this));

        uint256 amountETH = amounts[amounts.length - 1];
        IWETH(WETH).withdraw(amountETH);

        (bool success,) = to.call{value: amountETH}("");
        require(success, "ETH_TRANSFER_FAILED");
    }

    function swapTokensForExactETH(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts) {
        require(path[path.length - 1] == address(WETH), "INVALID_PATH");
        amounts = getAmountsIn(amountOut, path);
        require(amounts[0] <= amountInMax, "EXCESSIVE_INPUT_AMOUNT");

        IERC20(path[0]).safeTransferFrom(msg.sender, factory.getPair(path[0], path[1]), amounts[0]);

        _swap(amounts, path, address(this));

        IWETH(WETH).withdraw(amounts[amounts.length - 1]);

        (bool success,) = to.call{value: amounts[amounts.length - 1]}("");
        require(success, "ETH_TRANSFER_FAILED");
    }

    function wrapLP(address pair, uint256 amount, uint256 nftId, bool addingLiquidity) public {
        if (!addingLiquidity) {
            IERC20(pair).transferFrom(msg.sender, address(LPNFT), amount);
        }

        if (nftId == 0) {
            LPNFT.mint(msg.sender, pair);
        } else if (nftId > 0) {
            require(LPNFT.ownerOf(nftId) == msg.sender, "this NFT is not dosn't belong to this user");
            (, address _pool,,) = LPNFT.nftMetadata(nftId);
            require(_pool == pair, "those are not same pool");
            LPNFT.addLP(nftId, pair);
        }
    }

    function unWrap(uint256 nftId, uint256 amount, address to) public {
        require(LPNFT.ownerOf(nftId) == msg.sender, "this NFT is not dosn't belong to this user");
        LPNFT.removeLP(nftId, to, amount);
    }
}

contract LPNFT is ERC721, ReentrancyGuard {
    address public routerAddress;
    address public governanceAddress;

    modifier onlyGovernor() {
        require(msg.sender == governanceAddress, "Only Governor can lock");
        _;
    }

    uint256 internal _nextNftId = 1;

    mapping(address => uint256) private poolReserves;
    mapping(uint256 => Position) public nftMetadata;

    function getPosition(uint256 _id) external view returns (Position memory) {
        return nftMetadata[_id];
    }

    constructor(address _router, address _governor) ERC721("Liquidity NFT", "LPNFT") {
        routerAddress = _router;
        governanceAddress = _governor;
    }

    function lockNFT(uint256 _tokenId, uint256 _duration) external onlyGovernor {
        // require(_exists(_tokenId), "NFT doesn't exist");
        nftMetadata[_tokenId].lockedUntil = block.timestamp + _duration;
    }

    function getNextId() private returns (uint256) {
        uint256 tokenId = _nextNftId;
        _nextNftId++;
        return tokenId;
    }

    function mint(address to, address _poolAddress) public {
        require(msg.sender == routerAddress, "only router can call this function");
        uint256 amount = IERC20(_poolAddress).balanceOf(address(this)) - poolReserves[_poolAddress];
        require(amount > 0, "can't deposit zero tokens");

        uint256 newItemId = getNextId();
        nftMetadata[newItemId] = Position({
            lpAmount: amount,
            poolAddress: _poolAddress,
            lastTransferTimestemp: block.timestamp,
            tokenId: newItemId,
            lockedUntil: 0
        });
        poolReserves[_poolAddress] += amount;
        _safeMint(to, newItemId);
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        address from = _ownerOf(tokenId);
        Position storage p = nftMetadata[tokenId];

        // if it's nor mint (from != address(0)) and NFT has blocked
        if (from != address(0)) {
            require(block.timestamp >= nftMetadata[tokenId].lockedUntil, "NFT is locked for DAO");
        }

        if (from != address(0) && to != address(0)) {
            p.lastTransferTimestemp = block.timestamp;
        }

        // Call OPZ logic, that update balances and owners
        return super._update(to, tokenId, auth);
    }

    function removeLP(uint256 _tokenId, address to, uint256 amountUnWrap) public nonReentrant {
        require(msg.sender == routerAddress, "only router can call this function");
        require(block.timestamp >= nftMetadata[_tokenId].lockedUntil, "NFT locked");
        Position storage p = nftMetadata[_tokenId];
        (uint256 _amount, address _poolAddress) = (p.lpAmount, p.poolAddress);

        require(_amount > 0, "NFT hasn't any LP tokens");
        require(_amount >= amountUnWrap, "user hasn't enough LP tokens in NFT");
        p.lpAmount -= amountUnWrap;
        IERC20(_poolAddress).transfer(to, amountUnWrap);
        poolReserves[_poolAddress] -= amountUnWrap;

        if (_amount == amountUnWrap) {
            _burn(_tokenId);
            delete nftMetadata[_tokenId];
        }
    }

    function addLP(uint256 _tokenId, address _poolAddress) public nonReentrant {
        require(msg.sender == routerAddress, "only router can call this function");
        require(block.timestamp >= nftMetadata[_tokenId].lockedUntil, "NFT locked");
        Position storage p = nftMetadata[_tokenId];

        uint256 addedAmount = IERC20(_poolAddress).balanceOf(address(this)) - poolReserves[_poolAddress];
        require(addedAmount > 0, "can't add zero LP tokens");

        // time calculate
        uint256 currentAge = block.timestamp - p.lastTransferTimestemp;

        uint256 newAge = (currentAge * p.lpAmount) / (p.lpAmount + addedAmount);

        p.lastTransferTimestemp = block.timestamp - newAge;
        if (p.lastTransferTimestemp > block.timestamp) {
            p.lastTransferTimestemp = 0;
        }

        p.lpAmount += addedAmount;
        poolReserves[_poolAddress] += addedAmount;
    }
}
