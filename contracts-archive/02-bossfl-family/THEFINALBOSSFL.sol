// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

// Import Statements
import "@balancer-labs/v2-interfaces/contracts/vault/IVault.sol";
import "@balancer-labs/v2-interfaces/contracts/vault/IFlashLoanRecipient.sol";
import "@balancer-labs/v2-interfaces/contracts/solidity-utils/openzeppelin/IERC20.sol";
import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

// Main contract for executing arbitrage opportunities using flash loans
contract THEFINALBOSSFL is IFlashLoanRecipient {
    // State Variables
    IVault private constant vault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8); // Balancer vault address
    IUniswapV2Router02 public immutable sRouter; // Sushiswap router
    IUniswapV2Router02 public immutable uRouter; // Uniswap router
    address public owner; // Contract owner address
    bool public paused; // Contract paused state

    // Reentrancy Guard Variable
    bool private _entered; // Prevents reentrant calls

    // Struct to encapsulate arbitrage opportunity parameters
    struct ArbitrageOpportunity {
        // Address group (20 bytes each)
        address token0;              // First token in the pair
        address token1;              // Second token in the pair
        address tokenToBorrow;       // Token to borrow for the flash loan
        
        // Arrays group (dynamic size)
        address[] path0to1;          // Path for first swap
        address[] path1to0;          // Path for second swap

        // Large numbers group (32 bytes each)
        uint256 amount;              // Amount to borrow
        uint256 minAmountOut0to1;    // Minimum output for first swap
        uint256 minAmountOut1to0;    // Minimum output for second swap
        uint256 deadline;            // Timestamp for swap deadline
        uint256 estimatedGasCost;    // Estimated gas cost for the transaction
        uint256 netProfit;           // Net profit after all fees
        uint256 maxGasPrice;         // Maximum gas price willing to pay (cap)
        uint256 priceDifference;     // Price discrepancy percentage (in basis points)
        uint256 priorityFeeMultiplier; // Priority fee multiplier in percentage (e.g., 10 for 10%)
        uint256 gasPriceCap;         // Maximum gas price cap in wei
        uint256 currentGasPrice;     // Current gas price

        // Boolean group (1 byte)
        bool buyOnUniswap;           // Determines swap direction
    }

    // Custom Errors for better error handling
    error TransferFailed(address token, address to, uint256 amount);
    error InsufficientProfit(uint256 remainingAmount, uint256 totalRepayment);

    // Events for logging important actions
    event FlashLoanReceived(address indexed token, uint256 amount, uint256 fee, uint256 gasPrice);
    event ArbitrageExecuted(address indexed token0, address indexed token1, uint256 amount, uint256 profit, uint256 effectiveGasPrice);
    event TokensTransferred(address indexed token, address indexed to, uint256 amount);
    event SwapExecuted(address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut, uint256 gasPrice, uint256 expectedMin);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event EmergencyWithdraw(address indexed token, address indexed to, uint256 amount);
    event ContractPaused(bool paused);

    // Modifiers for access control and state management
    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _; // Continue execution
    }

    modifier whenNotPaused() {
        require(!paused, "Contract paused");
        _; // Continue execution
    }

    modifier nonReentrant() {
        require(!_entered, "Reentrant call");
        _entered = true; // Set to true to prevent reentrancy
        _; // Continue execution
        _entered = false; // Reset after execution
    }

    // Constructor to initialize the contract with router addresses
    constructor(address _sRouter, address _uRouter) {
        require(_sRouter != address(0) && _uRouter != address(0), "Invalid router");
        sRouter = IUniswapV2Router02(_sRouter);
        uRouter = IUniswapV2Router02(_uRouter);
        owner = msg.sender; // Set the contract deployer as the owner
        paused = false; // Set contract to active
    }

    // Owner Functions
    // Function to transfer ownership of the contract
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Invalid owner address");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner; // Update owner
    }

    // Function to pause or unpause the contract
    function setPaused(bool _paused) external onlyOwner {
        paused = _paused; // Update paused state
        emit ContractPaused(_paused);
    }

    // Emergency function to withdraw tokens from the contract
    function emergencyWithdraw(IERC20 token, address to, uint256 amount) external onlyOwner {
        require(to != address(0), "Invalid address");
        require(token.transfer(to, amount), "Transfer failed");
        emit EmergencyWithdraw(address(token), to, amount);
    }

    // Main function to execute arbitrage opportunities
    function executeArbitrage(ArbitrageOpportunity calldata opportunity) external whenNotPaused onlyOwner nonReentrant {
        require(block.timestamp <= opportunity.deadline, "Deadline expired");
        require(getEffectiveGasPrice(opportunity) <= opportunity.gasPriceCap, "Gas price exceeds cap");
        require(opportunity.amount > 0, "Amount must be greater than 0");
        require(opportunity.minAmountOut0to1 > 0, "MinAmountOut0to1 must be greater than 0");
        require(opportunity.minAmountOut1to0 > 0, "MinAmountOut1to0 must be greater than 0");
        require(opportunity.priceDifference > 0 && opportunity.priceDifference < 10000, "Invalid price difference");
        require(opportunity.priorityFeeMultiplier > 0 && opportunity.priorityFeeMultiplier <= 100, "Invalid priority fee multiplier");
        require(opportunity.gasPriceCap >= block.basefee, "Gas price cap below base fee");

        // Declare and initialize the tokens array
        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(opportunity.tokenToBorrow);

        // Declare and initialize the amounts array
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = opportunity.amount;

        // Initiate flash loan from the vault
        vault.flashLoan(
            this,
            tokens,
            amounts,
            abi.encode(opportunity) // Pass the opportunity data
        );
    }

    // Flash Loan Callback function to handle the received loan
    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    ) external override nonReentrant {
        require(msg.sender == address(vault), "Only vault can call"); // Ensure only the vault can call this function

        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity)); // Decode the opportunity data
        require(block.timestamp <= opportunity.deadline, "Deadline expired");
        require(getEffectiveGasPrice(opportunity) <= opportunity.gasPriceCap, "Gas price exceeds cap");

        uint256 totalRepayment = amounts[0] + feeAmounts[0]; // Total amount to repay

        emit FlashLoanReceived(address(tokens[0]), amounts[0], feeAmounts[0], getEffectiveGasPrice(opportunity)); // Log flash loan receipt

        uint256 token1Amount;
        uint256 token0Amount;

        // Execute swaps based on the buyOnUniswap flag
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
                getEffectiveGasPrice(opportunity),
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
                getEffectiveGasPrice(opportunity),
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
                getEffectiveGasPrice(opportunity),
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
                getEffectiveGasPrice(opportunity),
                opportunity.minAmountOut1to0
            );
        }

        require(token0Amount >= totalRepayment, "Insufficient return"); // Ensure enough tokens to repay

        // Transfer profits and remaining tokens to the owner
        _transferProfitsAndTokens(tokens[0], token0Amount, totalRepayment);
    }

    /// @notice Internal function to transfer profits and remaining tokens to the owner
    function _transferProfitsAndTokens(
        IERC20 token,
        uint256 token0Amount,
        uint256 totalRepayment
    ) internal {
        // Repay the flash loan first
        require(token.transfer(address(vault), totalRepayment), "Repayment failed");

        // Calculate remaining amount after repayment
        uint256 remainingAmount = token0Amount - totalRepayment; // This includes both loan and fee amounts

        // Transfer any remaining tokens to the owner's wallet
        if (remainingAmount > 0) {
            require(token.transfer(owner, remainingAmount), "Transfer to owner failed");
        }
    }

    // Internal Swap Functions
    function _swapOnUniswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal returns (uint256) {
        _safeApprove(IERC20(_path[0]), address(uRouter), _amountIn); // Approve the Uniswap router
        
        uint256[] memory amounts = uRouter.swapExactTokensForTokens(
            _amountIn,
            _amountOutMin,
            _path,
            address(this),
            block.timestamp + 1200 // Set a deadline for the swap
        );
        
        return amounts[amounts.length - 1]; // Return the amount received
    }

    function _swapOnSushiswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal returns (uint256) {
        _safeApprove(IERC20(_path[0]), address(sRouter), _amountIn); // Approve the Sushiswap router
        
        uint256[] memory amounts = sRouter.swapExactTokensForTokens(
            _amountIn,
            _amountOutMin,
            _path,
            address(this),
            block.timestamp + 1200 // Set a deadline for the swap
        );
        
        return amounts[amounts.length - 1]; // Return the amount received
    }

    // Calculate Effective Gas Price Based on block.basefee and Priority Fee Multiplier
    function getEffectiveGasPrice(ArbitrageOpportunity memory opportunity) internal view returns (uint256) {
        uint256 priorityFee = (block.basefee * opportunity.priorityFeeMultiplier) / 100; // Calculate priority fee
        uint256 effectiveGasPrice = block.basefee + priorityFee; // Total effective gas price
        return effectiveGasPrice;
    }

    // Safe Approval Function for ERC20 tokens
    function _safeApprove(IERC20 token, address spender, uint256 amount) internal {
        uint256 currentAllowance = token.allowance(address(this), spender);
        
        // Only reset approval if necessary
        if (currentAllowance < amount) {
            require(token.approve(spender, 0), "Reset approval failed");
            require(token.approve(spender, amount), "Approval failed");
        }
    }
}