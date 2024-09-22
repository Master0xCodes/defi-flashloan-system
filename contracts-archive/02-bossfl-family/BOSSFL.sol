// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0; // Allows for any version from 0.8.0 to 0.9.0

import "@balancer-labs/v2-interfaces/contracts/vault/IVault.sol";
import "@balancer-labs/v2-interfaces/contracts/vault/IFlashLoanRecipient.sol";
import "@balancer-labs/v2-interfaces/contracts/solidity-utils/openzeppelin/IERC20.sol"; // Keep this import
import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

contract BOSSFL is IFlashLoanRecipient {
    IVault private constant vault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8);
    IUniswapV2Router02 public immutable sRouter; // Sushiswap router
    IUniswapV2Router02 public immutable uRouter; // Uniswap router
    address public owner;

    // Struct to hold arbitrage opportunity details
    struct ArbitrageOpportunity {
        address token0; // First token in the pair (e.g., LINK)
        address token1; // Second token in the pair (e.g., WETH)
        uint256 amount; // Amount of token0 to borrow
        uint256 priceDifference; // Price discrepancy percentage (in basis points, e.g., 100 for 1%)
        address[] path0to1; // Path for swapping token0 to token1
        address[] path1to0; // Path for swapping token1 back to token0
    }

    // Events
    event FlashLoanReceived(address indexed token, uint256 amount, uint256 fee);
    event ArbitrageExecuted(address indexed token0, address indexed token1, uint256 amount, uint256 profit);
    event TokensTransferred(address indexed to, uint256 amount);
    event SwapExecuted(address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut);

    constructor(address _sRouter, address _uRouter) {
        sRouter = IUniswapV2Router02(_sRouter);
        uRouter = IUniswapV2Router02(_uRouter);
        owner = msg.sender;
    }

    // Function to execute arbitrage based on the opportunity
    function executeArbitrage(ArbitrageOpportunity calldata opportunity) external {
        // Prepare the tokens for flash loan
        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(opportunity.token0);

        // Flash loan amount
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = opportunity.amount;

        // Call the flash loan
        vault.flashLoan(this, tokens, amounts, abi.encode(opportunity));
    }

    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    ) external override {
        require(msg.sender == address(vault), "Only vault can call this function");

        // Decode the opportunity data
        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));

        // Emit Flash Loan Received event
        emit FlashLoanReceived(address(tokens[0]), amounts[0], feeAmounts[0]);

        // Perform the first swap (token0 to token1)
        _swapOnUniswap(opportunity.path0to1, amounts[0], 0); // Swap on Uniswap
        uint256 token1Amount = IERC20(opportunity.token1).balanceOf(address(this));

        // Emit Swap Executed event for Uniswap
        emit SwapExecuted(opportunity.token0, opportunity.token1, amounts[0], token1Amount);

        // Perform the second swap (token1 back to token0)
        _swapOnSushiswap(opportunity.path1to0, token1Amount, 0); // Swap on Sushiswap

        // Emit Swap Executed event for Sushiswap
        emit SwapExecuted(opportunity.token1, opportunity.token0, token1Amount, IERC20(opportunity.token0).balanceOf(address(this)));

        // Repay the flash loan
        uint256 totalRepayment = amounts[0] + feeAmounts[0]; // Calculate total repayment once
        IERC20(tokens[0]).transfer(address(vault), totalRepayment);

        // Transfer any remaining tokens to the owner
        uint256 remainingAmount = IERC20(tokens[0]).balanceOf(address(this));
        IERC20(tokens[0]).transfer(owner, remainingAmount);

        // Emit Tokens Transferred event
        emit TokensTransferred(owner, remainingAmount);

        // Emit Arbitrage Executed event
        emit ArbitrageExecuted(opportunity.token0, opportunity.token1, amounts[0], remainingAmount);
    }

    // Internal function to swap on Uniswap
    function _swapOnUniswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal {
        require(IERC20(_path[0]).approve(address(uRouter), _amountIn), "Uniswap approval failed.");
        uRouter.swapExactTokensForTokens(
            _amountIn,
            _amountOutMin,
            _path,
            address(this),
            block.timestamp + 1200
        );
    }

    // Internal function to swap on Sushiswap
    function _swapOnSushiswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal {
        require(IERC20(_path[0]).approve(address(sRouter), _amountIn), "Sushiswap approval failed.");
        sRouter.swapExactTokensForTokens(
            _amountIn,
            _amountOutMin,
            _path,
            address(this),
            block.timestamp + 1200
        );
    }
}