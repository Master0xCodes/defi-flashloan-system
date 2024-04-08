// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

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

interface IVault {
    function flashLoan(
        IFlashLoanRecipient recipient,
        IERC20[] memory tokens,
        uint256[] memory amounts,
        bytes memory userData
    ) external;
}

contract OptimizedArbitrage is Pausable, Ownable, IFlashLoanRecipient {
    IVault public vault;
    IUniswapV2Router02 public sRouter;
    IUniswapV2Router02 public uRouter;

    uint256 public constant SLIPPAGE_TOLERANCE = 50; // 0.5%
    uint256 public minProfitThreshold;

    event TradeExecuted(address indexed token0, address indexed token1, uint256 amount, uint256 profit);
    event TradeFailed(address indexed token0, address indexed token1, uint256 amount, string reason);
    event FlashLoanReceived(address indexed token, uint256 amount, uint256 fee);
    event SwapExecuted(string dex, address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut);
    event ProfitWithdrawn(address indexed token, address indexed recipient, uint256 amount);
    event VaultAddressUpdated(address newVault);
    event UniswapRouterAddressUpdated(address newRouter);
    event SushiswapRouterAddressUpdated(address newRouter);

    constructor(address _vault, address _sRouter, address _uRouter, uint256 _minProfitThreshold) Ownable(msg.sender) {
        vault = IVault(_vault);
        sRouter = IUniswapV2Router02(_sRouter);
        uRouter = IUniswapV2Router02(_uRouter);
        minProfitThreshold = _minProfitThreshold;
    }

    function updateVaultAddress(address _newVault) external onlyOwner {
        require(_newVault != address(0), "Invalid address");
        vault = IVault(_newVault);
        emit VaultAddressUpdated(_newVault);
    }

    function updateUniswapRouterAddress(address _newURouter) external onlyOwner {
        require(_newURouter != address(0), "Invalid address");
        uRouter = IUniswapV2Router02(_newURouter);
        emit UniswapRouterAddressUpdated(_newURouter);
    }

    function updateSushiswapRouterAddress(address _newSRouter) external onlyOwner {
        require(_newSRouter != address(0), "Invalid address");
        sRouter = IUniswapV2Router02(_newSRouter);
        emit SushiswapRouterAddressUpdated(_newSRouter);
    }

    function executeTrade(
        bool _startOnUniswap,
        address _token0,
        address _token1,
        uint256 _flashAmount
    ) external onlyOwner whenNotPaused {
        bytes memory data = abi.encode(_startOnUniswap, _token0, _token1);

        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(_token0);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = _flashAmount;

        try vault.flashLoan(this, tokens, amounts, data) {
            uint256 profit = IERC20(_token0).balanceOf(address(this));
            require(profit >= minProfitThreshold, "Profit below threshold");
            emit TradeExecuted(_token0, _token1, _flashAmount, profit);
        } catch Error(string memory reason) {
            emit TradeFailed(_token0, _token1, _flashAmount, reason);
        } catch (bytes memory /*lowLevelData*/) {
            emit TradeFailed(_token0, _token1, _flashAmount, "Low level error");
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

    function withdrawProfit(address _token, uint256 _amount) external onlyOwner {
        require(_amount > 0, "Amount must be greater than 0");
        IERC20 token = IERC20(_token);
        uint256 balance = token.balanceOf(address(this));
        require(balance >= _amount, "Insufficient balance");

        require(token.transfer(owner(), _amount), "Transfer failed");
        emit ProfitWithdrawn(_token, owner(), _amount);
    }

    function withdrawAllProfit(address _token) external onlyOwner {
        IERC20 token = IERC20(_token);
        uint256 balance = token.balanceOf(address(this));
        require(balance > 0, "No balance to withdraw");

        require(token.transfer(owner(), balance), "Transfer failed");
        emit ProfitWithdrawn(_token, owner(), balance);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}