// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "@balancer-labs/v2-interfaces/contracts/vault/IVault.sol";
import "@balancer-labs/v2-interfaces/contracts/vault/IFlashLoanRecipient.sol";
import "@balancer-labs/v2-interfaces/contracts/solidity-utils/openzeppelin/IERC20.sol";
import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

contract FINALBOSSFL is IFlashLoanRecipient {
    // State variables
    IVault private constant vault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8);
    IUniswapV2Router02 public immutable sRouter;
    IUniswapV2Router02 public immutable uRouter;
    address public owner;
    bool public paused;
    
    // Block gas limit with 20% safety margin
    uint256 private constant MAX_GAS_LIMIT = 30_000_000; // 80% of block gas limit

    // Reorganized struct for better memory packing
    struct ArbitrageOpportunity {
        // Address group (20 bytes each)
        address token0;              // First token in the pair
        address token1;              // Second token in the pair
        address tokenToBorrow;       // Token to borrow for the flash loan
        
        // Arrays group (dynamic size)
        address[] path0to1;          // Path for first swap
        address[] path1to0;          // Path for second swap
        uint256[] feeAmounts;        // Flash loan fees for each token
        
        // Large numbers group (32 bytes each)
        uint256 amount;              // Amount to borrow
        uint256 minAmountOut0to1;    // Minimum output for first swap
        uint256 minAmountOut1to0;    // Minimum output for second swap
        uint256 deadline;            // Timestamp for swap deadline
        uint256 estimatedGasCost;    // Estimated gas cost for the transaction
        uint256 netProfit;           // Net profit after all fees
        uint256 maxGasPrice;         // Maximum gas price willing to pay
        uint256 currentGasPrice;     // Current gas price from client
        uint256 priceDifference;     // Price discrepancy percentage (in basis points)
        
        // Boolean group (1 byte)
        bool buyOnUniswap;           // Determines swap direction
    }

    // Events
    event FlashLoanReceived(
        address indexed token, 
        uint256 amount, 
        uint256 fee, 
        uint256 gasPrice
    );
    
    event ArbitrageExecuted(
        address indexed token0, 
        address indexed token1, 
        uint256 amount, 
        uint256 profit,
        uint256 gasUsed,
        uint256 effectiveGasPrice
    );
    
    event TokensTransferred(
        address indexed to, 
        uint256 amount
    );
    
    event SwapExecuted(
        address indexed tokenIn, 
        address indexed tokenOut, 
        uint256 amountIn, 
        uint256 amountOut,
        uint256 gasPrice,
        uint256 expectedMin
    );
    
    event OwnershipTransferred(
        address indexed previousOwner, 
        address indexed newOwner
    );
    
    event EmergencyWithdraw(
        address indexed token, 
        address indexed to, 
        uint256 amount
    );
    
    event ContractPaused(bool paused);

    // Modifiers
    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    modifier whenNotPaused() {
        require(!paused, "Contract paused");
        _;
    }

    constructor(address _sRouter, address _uRouter) {
        require(_sRouter != address(0) && _uRouter != address(0), "Invalid router");
        sRouter = IUniswapV2Router02(_sRouter);
        uRouter = IUniswapV2Router02(_uRouter);
        owner = msg.sender;
        paused = false;
    }

    // Owner functions
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Invalid owner address");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit ContractPaused(_paused);
    }

    function emergencyWithdraw(IERC20 token, address to, uint256 amount) external onlyOwner {
        require(to != address(0), "Invalid address");
        require(token.transfer(to, amount), "Transfer failed");
        emit EmergencyWithdraw(address(token), to, amount);
    }

    // Main arbitrage execution
    function executeArbitrage(ArbitrageOpportunity calldata opportunity) external whenNotPaused onlyOwner {
        require(validateArbitrageOpportunity(opportunity), "Invalid arbitrage parameters");
        require(block.timestamp <= opportunity.deadline, "Deadline expired");
        require(gasleft() >= opportunity.estimatedGasCost, "Insufficient gas");
        require(tx.gasprice <= opportunity.maxGasPrice, "Gas price too high");
        
        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(opportunity.tokenToBorrow);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = opportunity.amount;

        vault.flashLoan(
            this,
            tokens,
            amounts,
            abi.encode(opportunity)
        );
    }

    // Updated validation function
    function validateArbitrageOpportunity(ArbitrageOpportunity memory opportunity) internal view returns (bool) {
        // Address validations
        require(opportunity.token0 != address(0), "Invalid token0 address");
        require(opportunity.token1 != address(0), "Invalid token1 address");
        require(opportunity.tokenToBorrow != address(0), "Invalid borrow token address");
        
        // Fee amounts validation
        require(opportunity.feeAmounts.length > 0, "Invalid fee amounts");
        
        // Path validations with length checks
        require(opportunity.path0to1.length >= 2 && opportunity.path0to1.length <= 3, "Invalid path0to1 length");
        require(opportunity.path1to0.length >= 2 && opportunity.path1to0.length <= 3, "Invalid path1to0 length");
        require(opportunity.path0to1[0] == opportunity.token0, "Invalid path0to1 start");
        require(opportunity.path0to1[opportunity.path0to1.length - 1] == opportunity.token1, "Invalid path0to1 end");
        require(opportunity.path1to0[0] == opportunity.token1, "Invalid path1to0 start");
        require(opportunity.path1to0[opportunity.path1to0.length - 1] == opportunity.token0, "Invalid path1to0 end");
        
        // Basic amount validations
        require(opportunity.amount > 0, "Amount must be greater than 0");
        require(opportunity.minAmountOut0to1 > 0, "MinAmountOut0to1 must be greater than 0");
        require(opportunity.minAmountOut1to0 > 0, "MinAmountOut1to0 must be greater than 0");
        
        // Gas price validations
        require(opportunity.maxGasPrice >= tx.gasprice, "Gas price exceeds max");
        require(opportunity.currentGasPrice > 0, "Invalid gas price");
        
        // Deadline validation
        require(opportunity.deadline > block.timestamp, "Invalid deadline");
        
        // Profit validation with gas consideration
        require(opportunity.netProfit > opportunity.estimatedGasCost * opportunity.currentGasPrice, "Unprofitable with gas");
        
        // Price difference validation (in basis points)
        require(opportunity.priceDifference > 0, "No price difference");
        require(opportunity.priceDifference < 10000, "Unrealistic price difference");
        
        return true;
    }

    // Safe approval function
    function _safeApprove(IERC20 token, address spender, uint256 amount) internal {
        uint256 currentAllowance = token.allowance(address(this), spender);
        
        if (currentAllowance != 0 && currentAllowance != amount) {
            require(token.approve(spender, 0), "Reset approval failed");
        }
        
        require(token.approve(spender, amount), "Approval failed");
    }

    // Flash loan callback
    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    ) external override {
        require(msg.sender == address(vault), "Only vault can call");
        require(gasleft() >= MAX_GAS_LIMIT, "Insufficient gas");

        uint256 startGas = gasleft();

        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));
        require(validateArbitrageOpportunity(opportunity), "Invalid arbitrage parameters");
        require(tx.gasprice <= opportunity.maxGasPrice, "Gas price too high");

        uint256 totalRepayment;
        unchecked {
            totalRepayment = amounts[0] + feeAmounts[0];
        }

        emit FlashLoanReceived(address(tokens[0]), amounts[0], feeAmounts[0], tx.gasprice);

        uint256 token1Amount;
        uint256 token0Amount;

        if (opportunity.buyOnUniswap) {
            token1Amount = _swapOnUniswap(
                opportunity.path0to1,
                amounts[0],
                opportunity.minAmountOut0to1
            );
            emit SwapExecuted(
                opportunity.token0,
                opportunity.token1,
                amounts[0],
                token1Amount,
                tx.gasprice,
                opportunity.minAmountOut0to1
            );

            token0Amount = _swapOnSushiswap(
                opportunity.path1to0,
                token1Amount,
                opportunity.minAmountOut1to0
            );
            emit SwapExecuted(
                opportunity.token1,
                opportunity.token0,
                token1Amount,
                token0Amount,
                tx.gasprice,
                opportunity.minAmountOut1to0
            );
        } else {
            token1Amount = _swapOnSushiswap(
                opportunity.path0to1,
                amounts[0],
                opportunity.minAmountOut0to1
            );
            emit SwapExecuted(
                opportunity.token0,
                opportunity.token1,
                amounts[0],
                token1Amount,
                tx.gasprice,
                opportunity.minAmountOut0to1
            );

            token0Amount = _swapOnUniswap(
                opportunity.path1to0,
                token1Amount,
                opportunity.minAmountOut1to0
            );
            emit SwapExecuted(
                opportunity.token1,
                opportunity.token0,
                token1Amount,
                token0Amount,
                tx.gasprice,
                opportunity.minAmountOut1to0
            );
        }

        require(token0Amount >= totalRepayment, "Insufficient return");

        unchecked {
            uint256 remainingAmount = token0Amount - totalRepayment;
            uint256 gasUsed = startGas - gasleft();
            uint256 actualGasCost = gasUsed * tx.gasprice;
            
            require(remainingAmount >= opportunity.netProfit + actualGasCost, "Net profit not sufficient");

            require(IERC20(tokens[0]).transfer(address(vault), totalRepayment), "Repayment failed");

            if (remainingAmount > 0) {
                uint256 finalProfit = remainingAmount - actualGasCost;
                require(IERC20(tokens[0]).transfer(owner, finalProfit), "Profit transfer failed");
                emit TokensTransferred(owner, finalProfit);
            }

            emit ArbitrageExecuted(
                opportunity.token0,
                opportunity.token1,
                amounts[0],
                remainingAmount - actualGasCost,
                gasUsed,
                tx.gasprice
            );
        }
    }

    // Internal swap functions
    function _swapOnUniswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal returns (uint256) {
        _safeApprove(IERC20(_path[0]), address(uRouter), _amountIn);
        
        uint256[] memory amounts = uRouter.swapExactTokensForTokens(
            _amountIn,
            _amountOutMin,
            _path,
            address(this),
            block.timestamp + 1200
        );
        
        return amounts[amounts.length - 1];
    }

    function _swapOnSushiswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal returns (uint256) {
        _safeApprove(IERC20(_path[0]), address(sRouter), _amountIn);
        
        uint256[] memory amounts = sRouter.swapExactTokensForTokens(
            _amountIn,
            _amountOutMin,
            _path,
            address(this),
            block.timestamp + 1200
        );
        
        return amounts[amounts.length - 1];
    }
}