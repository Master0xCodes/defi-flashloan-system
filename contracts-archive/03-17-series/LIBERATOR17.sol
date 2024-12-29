// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

// Import Statements
import "@balancer-labs/v2-interfaces/contracts/vault/IVault.sol";
import "@balancer-labs/v2-interfaces/contracts/vault/IFlashLoanRecipient.sol";
import "@balancer-labs/v2-interfaces/contracts/solidity-utils/openzeppelin/IERC20.sol";
import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

/**
 * @title LIBERATOR17 - Advanced Flash Loan Arbitrage Contract
 * @notice Executes arbitrage opportunities between Uniswap and Sushiswap using Balancer flash loans
 * @dev Implements comprehensive validations and security checks for flash loan operations
 */
contract LIBERATOR17 is IFlashLoanRecipient {
    // State Variables
    IVault private constant vault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8);
    IUniswapV2Router02 public immutable sRouter;
    IUniswapV2Router02 public immutable uRouter;
    address public owner;
    bool public paused;
    bool private _entered;

    // Custom Errors
    error TransferFailed(address token, address to, uint256 amount);
    error InsufficientProfit(uint256 remainingAmount, uint256 totalRepayment);
    error GasPriceExceeded(uint256 gasPrice, uint256 maxGasPrice);
    error InvalidPathLength(uint256 length);
    error InvalidTokenInPath(address token);
    error InvalidTokenAddress();
    error InvalidRouterAddress();
    error DeadlineExpired();
    error AmountTooLow();
    error UnprofitableArbitrage();
    error InvalidPriceDifference();
    error InvalidPriorityFee();
    error GasPriceBelowBase();
    error GasPriceAboveCap();
    error InvalidGasCostEstimate();
    error PathValidationFailed();
    error InvalidOwnerAddress();
    error ReentrantCall();
    error ContractPausedError(); // Renamed to avoid conflict
    error NotOwner();

    struct ArbitrageOpportunity {
        // Address group (20 bytes each)
        address token0;
        address token1;
        address tokenToBorrow;
        
        // Arrays group (dynamic size)
        address[] path0to1;
        address[] path1to0;

        // Large numbers group (32 bytes each)
        uint256 amount;
        uint256 minAmountOut0to1;
        uint256 minAmountOut1to0;
        uint256 deadline;
        uint256 estimatedGasCost;
        uint256 netProfit;
        uint256 maxGasPrice;
        uint256 priceDifference;
        uint256 priorityFeeMultiplier;
        uint256 gasPriceCap;
        uint256 currentGasPrice;

        // Boolean group (1 byte)
        bool buyOnUniswap;
    }

    // Events
    event FlashLoanReceived(address indexed token, uint256 amount, uint256 fee, uint256 gasPrice);
    event ArbitrageExecuted(address indexed token0, address indexed token1, uint256 amount, uint256 profit, uint256 effectiveGasPrice);
    event TokensTransferred(address indexed token, address indexed to, uint256 amount);
    event SwapExecuted(address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut, uint256 gasPrice, uint256 expectedMin);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event EmergencyWithdraw(address indexed token, address indexed to, uint256 amount);
    event ContractPaused(bool paused); // This remains unchanged

    // Modifiers
    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier whenNotPaused() {
        if (paused) revert ContractPausedError(); // Updated to use the renamed error
        _;
    }

    modifier nonReentrant() {
        if (_entered) revert ReentrantCall();
        _entered = true;
        _;
        _entered = false;
    }

    // Constructor
    constructor(address _sRouter, address _uRouter) {
        if (_sRouter == address(0) || _uRouter == address(0)) revert InvalidRouterAddress();
        sRouter = IUniswapV2Router02(_sRouter);
        uRouter = IUniswapV2Router02(_uRouter);
        owner = msg.sender;
        paused = false;
    }

    // Public/External Functions
    function executeArbitrage(ArbitrageOpportunity calldata opportunity) external whenNotPaused onlyOwner nonReentrant {
        // Ensure the amount is greater than zero
        require(opportunity.amount > 0, "Amount must be greater than zero");

        if (!validateArbitrageOpportunity(opportunity)) revert PathValidationFailed();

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

    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    ) external override nonReentrant {
        // Ensure the caller is the vault
        require(msg.sender == address(vault), "Only vault can call");

        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));
        
        // Validate the amounts and fee amounts received
        require(amounts.length > 0 && amounts[0] > 0, "Invalid amounts received");
        require(feeAmounts.length > 0 && feeAmounts[0] >= 0, "Invalid fee amounts received"); // Allow zero fees

        if (!validateArbitrageOpportunity(opportunity)) revert PathValidationFailed();

        uint256 totalRepayment;
        unchecked {
            totalRepayment = amounts[0] + feeAmounts[0];
        }

        emit FlashLoanReceived(address(tokens[0]), amounts[0], feeAmounts[0], getEffectiveGasPrice(opportunity));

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

        unchecked {
            uint256 remainingAmount = token0Amount - totalRepayment;
            if (remainingAmount <= 0) revert InsufficientProfit(remainingAmount, totalRepayment);

            _transferProfitsAndTokens(tokens[0], token0Amount, totalRepayment);

            emit ArbitrageExecuted(
                opportunity.token0,
                opportunity.token1,
                amounts[0],
                remainingAmount,
                getEffectiveGasPrice(opportunity)
            );
        }
    }

    // Internal Functions
    function _transferProfitsAndTokens(
        IERC20 token,
        uint256 token0Amount,
        uint256 totalRepayment
    ) internal {
        require(token0Amount >= totalRepayment, "Total repayment exceeds token amount");

        if (!token.transfer(address(vault), totalRepayment)) revert TransferFailed(address(token), address(vault), totalRepayment);

        unchecked {
            uint256 remainingAmount = token0Amount - totalRepayment;
            if (remainingAmount > 0) {
                if (!token.transfer(owner, remainingAmount)) revert TransferFailed(address(token), owner, remainingAmount);
                emit TokensTransferred(address(token), owner, remainingAmount);
            }
        }
    }

    function _swapOnUniswap(
        address[] memory _path,
        uint256 _amountIn,
        uint256 _amountOutMin
    ) internal returns (uint256) {
        require(_amountIn > 0, "Amount in must be greater than zero");
        validatePath(_path, _path[0], _path[_path.length - 1]);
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
        require(_amountIn > 0, "Amount in must be greater than zero");
        validatePath(_path, _path[0], _path[_path.length - 1]);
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

    function getEffectiveGasPrice(ArbitrageOpportunity memory opportunity) internal view returns (uint256) {
        uint256 priorityFee = (block.basefee * opportunity.priorityFeeMultiplier) / 100;
        uint256 effectiveGasPrice = block.basefee + priorityFee;
        return effectiveGasPrice;
    }

    function _safeApprove(IERC20 token, address spender, uint256 amount) internal {
        uint256 currentAllowance = token.allowance(address(this), spender);
        
        if (currentAllowance < amount) {
            if (!token.approve(spender, 0)) revert TransferFailed(address(token), spender, 0);
            if (!token.approve(spender, amount)) revert TransferFailed(address(token), spender, amount);
        }
    }

    // Utility Functions
    function validateArbitrageOpportunity(ArbitrageOpportunity memory opportunity) internal view returns (bool) {
        // Token address validations
        if (opportunity.token0 == address(0) || 
            opportunity.token1 == address(0) || 
            opportunity.tokenToBorrow == address(0)) revert InvalidTokenAddress();

        // Basic parameter validations
        if (opportunity.amount == 0) revert AmountTooLow();
        if (opportunity.minAmountOut0to1 == 0) revert AmountTooLow();
        if (opportunity.minAmountOut1to0 == 0) revert AmountTooLow();
        if (block.timestamp > opportunity.deadline) revert DeadlineExpired();
        
        // Price and fee validations
        if (opportunity.priceDifference == 0 || opportunity.priceDifference >= 10000) revert InvalidPriceDifference();
        if (opportunity.priorityFeeMultiplier == 0 || opportunity.priorityFeeMultiplier > 100) revert InvalidPriorityFee();
        if (opportunity.gasPriceCap < block.basefee) revert GasPriceBelowBase();
        if (opportunity.currentGasPrice > opportunity.gasPriceCap) revert GasPriceAboveCap();
        if (opportunity.estimatedGasCost == 0) revert InvalidGasCostEstimate();

        // Path validations
        validatePath(opportunity.path0to1, opportunity.token0, opportunity.token1);
        validatePath(opportunity.path1to0, opportunity.token1, opportunity.token0);

        // Gas price validation
        uint256 effectiveGasPrice = getEffectiveGasPrice(opportunity);
        if (effectiveGasPrice > opportunity.maxGasPrice) revert GasPriceExceeded(effectiveGasPrice, opportunity.maxGasPrice);

        // Profit validation
        uint256 totalGasCost = opportunity.estimatedGasCost * effectiveGasPrice;
        if (opportunity.netProfit <= totalGasCost) revert UnprofitableArbitrage();

        return true;
    }

    function validatePath(address[] memory path, address expectedStart, address expectedEnd) internal pure {
        if (path.length < 2) revert InvalidPathLength(path.length);
        if (path[0] != expectedStart) revert InvalidTokenInPath(path[0]);
        if (path[path.length - 1] != expectedEnd) revert InvalidTokenInPath(path[path.length - 1]);
        
        for (uint i = 0; i < path.length;) {
            if (path[i] == address(0)) revert InvalidTokenInPath(address(0));
            unchecked { ++i; }
        }
    }

    // Ownership and Control Functions
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidOwnerAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit ContractPaused(_paused);
    }

    function emergencyWithdraw(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert InvalidTokenAddress();
        if (!token.transfer(to, amount)) revert TransferFailed(address(token), to, amount);
        emit EmergencyWithdraw(address(token), to, amount);
    }
}