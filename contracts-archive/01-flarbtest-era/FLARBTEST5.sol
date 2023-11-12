// SPDX-License-Identifier: MIT
pragma solidity ^0.8.10;

import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

interface IFlashLoanRecipient {
    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    ) external;
}

interface IBalancerVault {
    function flashLoan(
        IFlashLoanRecipient recipient,
        IERC20[] memory tokens,
        uint256[] memory amounts,
        bytes memory userData
    ) external;
}

contract OptimizedArbitrage is Pausable, Ownable, IFlashLoanRecipient {
    IBalancerVault public immutable vault;
    IUniswapV2Router02 public sRouter;
    IUniswapV2Router02 public uRouter;

    uint256 public constant SLIPPAGE_TOLERANCE = 50; // 0.5%
    uint256 public constant EXECUTION_DELAY = 2; // 2 blocks delay for front-running protection
    uint256 public minProfitThreshold; // Minimum profit threshold in base tokens (e.g., WETH)

    mapping(bytes32 => uint256) public pendingTrades;

    event TradeExecuted(address indexed token0, address indexed token1, uint256 amount, uint256 profit);
    event TradeFailed(address indexed token0, address indexed token1, uint256 amount, string reason);
    event Withdrawn(address indexed token, address indexed to, uint256 amount);
    event ETHWithdrawn(address indexed to, uint256 amount);
    event ContractPaused(address indexed by);
    event ContractUnpaused(address indexed by);
    event FlashLoanReceived(address indexed token, uint256 amount, uint256 fee);
    event SwapExecuted(string dex, address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut);
    event ContractDeployed(address indexed owner, address vault, address sushiRouter, address uniswapRouter);
    event ETHReceived(address indexed sender, uint256 amount);
    event RouterUpdated(string routerType, address oldRouter, address newRouter);
    event MinProfitThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);
    event TradePending(bytes32 indexed tradeHash, address indexed token0, address indexed token1, uint256 amount, uint256 executionBlock);

    constructor(address _vault, address _sRouter, address _uRouter, uint256 _minProfitThreshold) Ownable(msg.sender) {
        vault = IBalancerVault(_vault);
        sRouter = IUniswapV2Router02(_sRouter);
        uRouter = IUniswapV2Router02(_uRouter);
        minProfitThreshold = _minProfitThreshold;
        emit ContractDeployed(msg.sender, _vault, _sRouter, _uRouter);
    }

    function updateRouter(bool isSushiSwap, address newRouter) external onlyOwner {
        require(newRouter != address(0), "Invalid router address");
        address oldRouter;
        if (isSushiSwap) {
            oldRouter = address(sRouter);
            sRouter = IUniswapV2Router02(newRouter);
        } else {
            oldRouter = address(uRouter);
            uRouter = IUniswapV2Router02(newRouter);
        }
        emit RouterUpdated(isSushiSwap ? "SushiSwap" : "Uniswap", oldRouter, newRouter);
    }

    function updateMinProfitThreshold(uint256 newThreshold) external onlyOwner {
        uint256 oldThreshold = minProfitThreshold;
        minProfitThreshold = newThreshold;
        emit MinProfitThresholdUpdated(oldThreshold, newThreshold);
    }

    function executeTrade(
        bool _startOnUniswap,
        address _token0,
        address _token1,
        uint256 _flashAmount
    ) external onlyOwner whenNotPaused {
        require(checkProfitability(_startOnUniswap, _token0, _token1, _flashAmount), "Trade not profitable");

        uint256 executionBlock = block.number + EXECUTION_DELAY;
        bytes32 tradeHash = keccak256(abi.encodePacked(_startOnUniswap, _token0, _token1, _flashAmount, executionBlock));
        pendingTrades[tradeHash] = executionBlock;

        emit TradePending(tradeHash, _token0, _token1, _flashAmount, executionBlock);
    }

    function executeDelayedTrade(
        bool _startOnUniswap,
        address _token0,
        address _token1,
        uint256 _flashAmount,
        bytes32 _tradeHash
    ) external onlyOwner whenNotPaused {
        uint256 executionBlock = pendingTrades[_tradeHash];
        require(executionBlock != 0, "Trade not pending");
        require(block.number >= executionBlock, "Execution delay not met");

        delete pendingTrades[_tradeHash];

        uint256 balanceBefore = IERC20(_token0).balanceOf(address(this));

        bytes memory data = abi.encode(_startOnUniswap, _token0, _token1);

        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(_token0);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = _flashAmount;

        try vault.flashLoan(this, tokens, amounts, data) {
            uint256 balanceAfter = IERC20(_token0).balanceOf(address(this));
            uint256 profit = balanceAfter > balanceBefore ? balanceAfter - balanceBefore : 0;
            require(profit >= minProfitThreshold, "Profit below threshold");
            emit TradeExecuted(_token0, _token1, _flashAmount, profit);
        } catch Error(string memory reason) {
            emit TradeFailed(_token0, _token1, _flashAmount, reason);
        } catch (bytes memory /*lowLevelData*/) {
            emit TradeFailed(_token0, _token1, _flashAmount, "Low level error");
        }
    }

    function checkProfitability(
        bool _startOnUniswap,
        address _token0,
        address _token1,
        uint256 _flashAmount
    ) public view returns (bool) {
        uint256 amountOut1 = getExpectedOutput(_startOnUniswap, _token0, _token1, _flashAmount);
        uint256 amountOut2 = getExpectedOutput(!_startOnUniswap, _token1, _token0, amountOut1);

        if (amountOut2 <= _flashAmount) {
            return false; // No profit
        }
        uint256 expectedProfit = amountOut2 - _flashAmount;

        return expectedProfit >= minProfitThreshold;
    }

    function getExpectedOutput(bool _isUniswap, address _tokenIn, address _tokenOut, uint256 _amountIn) internal view returns (uint256) {
        address[] memory path = new address[](2);
        path[0] = _tokenIn;
        path[1] = _tokenOut;

        if (_isUniswap) {
            return uRouter.getAmountsOut(_amountIn, path)[1];
        } else {
            return sRouter.getAmountsOut(_amountIn, path)[1];
        }
    }

    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    ) external override {
        require(msg.sender == address(vault), "Unauthorized");

        emit FlashLoanReceived(address(tokens[0]), amounts[0], feeAmounts[0]);

        (bool startOnUniswap, address token0, address token1) = abi.decode(
            userData,
            (bool, address, address)
        );

        address[] memory path = new address[](2);
        path[0] = token0;
        path[1] = token1;

        try this.executeArbitrage(startOnUniswap, path, amounts[0]) {
            // Arbitrage executed successfully
        } catch Error(string memory reason) {
            emit TradeFailed(token0, token1, amounts[0], reason);
        } catch (bytes memory /*lowLevelData*/) {
            emit TradeFailed(token0, token1, amounts[0], "Low level error");
        }

        require(IERC20(token0).transfer(address(vault), amounts[0] + feeAmounts[0]), "Flash loan repayment failed");
    }

    function executeArbitrage(bool _startOnUniswap, address[] memory _path, uint256 _amount) external {
        require(msg.sender == address(this), "Only callable by the contract itself");

        if (_startOnUniswap) {
            uint256 amountOut = _swapOnUniswap(_path, _amount, 0);
            
            address[] memory reversePath = new address[](2);
            reversePath[0] = _path[1];
            reversePath[1] = _path[0];
            _swapOnSushiswap(reversePath, amountOut, _amount);
        } else {
            uint256 amountOut = _swapOnSushiswap(_path, _amount, 0);
            
            address[] memory reversePath = new address[](2);
            reversePath[0] = _path[1];
            reversePath[1] = _path[0];
            _swapOnUniswap(reversePath, amountOut, _amount);
        }
    }

    function _swapOnUniswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _minAmountOut
    ) internal returns (uint256) {
        IERC20(_path[0]).approve(address(uRouter), _amountIn);
        
        uint256 minAmountOut = _minAmountOut > 0 ? _minAmountOut : _calculateMinAmountOut(uRouter, _path, _amountIn);

        uint256[] memory amounts = uRouter.swapExactTokensForTokens(
            _amountIn,
            minAmountOut,
            _path,
            address(this),
            block.timestamp
        );
        
        emit SwapExecuted("Uniswap", _path[0], _path[1], _amountIn, amounts[amounts.length - 1]);
        return amounts[amounts.length - 1];
    }

    function _swapOnSushiswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _minAmountOut
    ) internal returns (uint256) {
        IERC20(_path[0]).approve(address(sRouter), _amountIn);
        
        uint256 minAmountOut = _minAmountOut > 0 ? _minAmountOut : _calculateMinAmountOut(sRouter, _path, _amountIn);

        uint256[] memory amounts = sRouter.swapExactTokensForTokens(
            _amountIn,
            minAmountOut,
            _path,
            address(this),
            block.timestamp
        );
        
        emit SwapExecuted("Sushiswap", _path[0], _path[1], _amountIn, amounts[amounts.length - 1]);
        return amounts[amounts.length - 1];
    }

    function _calculateMinAmountOut(IUniswapV2Router02 router, address[] memory path, uint256 amountIn) internal view returns (uint256) {
        uint256[] memory amountsOut = router.getAmountsOut(amountIn, path);
        uint256 expectedAmountOut = amountsOut[amountsOut.length - 1];
        return expectedAmountOut * (10000 - SLIPPAGE_TOLERANCE) / 10000;
    }

    function withdrawToken(address _token, uint256 _amount) external onlyOwner {
        IERC20(_token).transfer(owner(), _amount);
        emit Withdrawn(_token, owner(), _amount);
    }

    function withdrawETH() external onlyOwner {
        uint256 balance = address(this).balance;
        payable(owner()).transfer(balance);
        emit ETHWithdrawn(owner(), balance);
    }

    function pause() external onlyOwner {
        _pause();
        emit ContractPaused(msg.sender);
    }

    function unpause() external onlyOwner {
        _unpause();
        emit ContractUnpaused(msg.sender);
    }

    receive() external payable {
        emit ETHReceived(msg.sender, msg.value);
    }
}