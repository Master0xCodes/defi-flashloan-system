// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

// ===============================
// Import Statements
// ===============================
import "@balancer-labs/v2-interfaces/contracts/vault/IVault.sol";
import "@balancer-labs/v2-interfaces/contracts/vault/IFlashLoanRecipient.sol";
import "@balancer-labs/v2-interfaces/contracts/solidity-utils/openzeppelin/IERC20.sol";

import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";
import "@uniswap/v3-periphery/contracts/interfaces/ISwapRouter.sol";

import "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import "@uniswap/v3-core/contracts/interfaces/callback/IUniswapV3FlashCallback.sol";

import "@uniswap/v3-periphery/contracts/libraries/TransferHelper.sol";

// ===============================
// Contract Definition
// ===============================
/**
 * @title SURVIVOR17
 * @dev Single contract embedding all DEX-specific swap logic for arbitrage.
 *      Includes flash loan functionality for Balancer V2 and Uniswap V3.
 *      No on-chain gas checks, no slippage checks, no min amounts.
 *      All advanced checks must be done off-chain (e.g., via callStatic).
 */
contract SURVIVOR17 is IFlashLoanRecipient, IUniswapV3FlashCallback {
    // ===============================
    // Enumerations
    // ===============================
    /// @dev Identifies which flash-lending source to use
    enum FlashSource {
        Balancer,
        UniswapV3
    }

    /// @dev Identifies which DEX to use for each aggregator swap step
    enum DEX {
        UniswapV2,
        SushiswapV2,
        UniswapV3,
        BalancerV2
    }

    /// @dev Identifies which Uniswap V3 swap mode to use
    enum UniV3SwapKind {
        ExactInputSingle,   // 0
        ExactInputMulti,    // 1
        ExactOutputSingle,  // 2
        ExactOutputMulti    // 3
    }

    // ===============================
    // Struct Definitions
    // ===============================
    /**
     * @dev SwapStep defines a single swap in the multi-step arbitrage route.
     * @param dex Which DEX to use (UniswapV2, SushiswapV2, UniswapV3, BalancerV2).
     * @param tokenIn  The token we are swapping from.
     * @param tokenOut The token we are swapping to.
     * @param amountIn How many tokens to swap. If 0, interpret as "use currentBalance".
     * @param extraData Encoded data for DEX-specific parameters (e.g., paths, poolIds).
     */
    struct SwapStep {
        DEX dex;
        address tokenIn;
        address tokenOut;
        uint256 amountIn; // If 0 => use currentBalance
        bytes extraData;
    }

    /**
     * @dev ArbitrageOpportunity configures the entire flash-lending + aggregator route.
     * @param flashSource Balancer or UniswapV3
     * @param flashData   Encoded flash parameters specific to the flashSource
     * @param steps       The list of SwapSteps to run in order
     */
    struct ArbitrageOpportunity {
        FlashSource flashSource;
        bytes flashData;      // Encoded data specific to flashSource
        SwapStep[] steps;     // Aggregator route steps
    }

    // ===============================
    // State Variables
    // ===============================
    IVault private immutable balancerVault;
    IUniswapV2Router02 public immutable uniswapV2Router;
    IUniswapV2Router02 public immutable sushiswapV2Router;
    ISwapRouter public immutable uniswapV3Router;

    address public owner;
    bool public paused;

    // ===============================
    // Events
    // ===============================
    event SwapExecuted(
        DEX indexed dex,
        address indexed tokenIn,
        address indexed tokenOut,
        uint256 amountIn,
        uint256 amountOut
    );

    event ArbitrageExecuted(
        address indexed tokenToBorrow,
        uint256 amountBorrowed,
        uint256 profit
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

    // ===============================
    // Modifiers
    // ===============================
    modifier onlyOwner() {
        require(msg.sender == owner, "SURVIVOR17: Not owner");
        _;
    }

    modifier whenNotPaused() {
        require(!paused, "SURVIVOR17: Contract paused");
        _;
    }

    // ===============================
    // Constructor
    // ===============================
    /**
     * @notice Initializes the SURVIVOR17 contract.
     * @param _owner The initial owner of the contract.
     * @param _uniswapV2Router Uniswap V2 router address.
     * @param _sushiswapV2Router SushiSwap V2 router address.
     * @param _uniswapV3Router Uniswap V3 router address.
     */
    constructor(
        address _owner,
        address _uniswapV2Router,
        address _sushiswapV2Router,
        address _uniswapV3Router
    ) {
        require(_owner != address(0), "SURVIVOR17: Invalid owner");
        require(
            _uniswapV2Router != address(0) &&
            _sushiswapV2Router != address(0) &&
            _uniswapV3Router != address(0),
            "SURVIVOR17: Invalid router"
        );

        balancerVault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8); // Balancer Vault (mainnet)
        owner = _owner;

        uniswapV2Router = IUniswapV2Router02(_uniswapV2Router);
        sushiswapV2Router = IUniswapV2Router02(_sushiswapV2Router);
        uniswapV3Router = ISwapRouter(_uniswapV3Router);

        paused = false;
    }

    // ===============================
    // Ownership & Control
    // ===============================
    /**
     * @notice Transfers ownership to a new owner.
     * @param newOwner The address of the new owner.
     */
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "SURVIVOR17: Invalid newOwner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /**
     * @notice Pauses or unpauses the contract.
     * @param _paused The new paused state.
     */
    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit ContractPaused(_paused);
    }

    /**
     * @notice Withdraw tokens in an emergency scenario.
     * @param token The ERC20 token to withdraw.
     * @param to The recipient address.
     * @param amount The amount to withdraw.
     */
    function emergencyWithdraw(
        IERC20 token,
        address to,
        uint256 amount
    ) external onlyOwner {
        require(to != address(0), "SURVIVOR17: Invalid recipient");
        require(token.transfer(to, amount), "SURVIVOR17: Transfer failed");
        emit EmergencyWithdraw(address(token), to, amount);
    }

    // ===============================
    // 1) Flash Loan Arbitrage
    // ===============================
    /**
     * @notice Executes an arbitrage opportunity using flash loans from Balancer or Uniswap V3.
     * @param opportunity The ArbitrageOpportunity struct defining the flash source, flash parameters, and swap steps.
     */
    function executeArbitrageOpportunity(ArbitrageOpportunity calldata opportunity)
        external
        whenNotPaused
        onlyOwner
    {
        if (opportunity.flashSource == FlashSource.Balancer) {
            _initiateBalancerFlash(opportunity);
        } else if (opportunity.flashSource == FlashSource.UniswapV3) {
            _initiateUniswapV3Flash(opportunity);
        } else {
            revert("SURVIVOR17: Unsupported flash source");
        }
    }

    // ===============================
    // 2) Internal Flash Initiation Functions
    // ===============================

    /**
     * @notice Internal function to initiate a Balancer flash loan.
     * @param opportunity The ArbitrageOpportunity struct.
     */
    function _initiateBalancerFlash(ArbitrageOpportunity calldata opportunity) internal {
        // Decode Balancer flashData: (address[] tokens, uint256[] amounts)
        (address[] memory tokenAddrs, uint256[] memory amounts) = abi.decode(opportunity.flashData, (address[], uint256[]));

        // Convert address[] to IERC20[]
        IERC20[] memory tokens = new IERC20[](tokenAddrs.length);
        for (uint256 i = 0; i < tokenAddrs.length; i++) {
            tokens[i] = IERC20(tokenAddrs[i]);
        }

        // Initiate Balancer flash loan
        balancerVault.flashLoan(
            IFlashLoanRecipient(address(this)),
            tokens,
            amounts,
            abi.encode(opportunity) // pass the opportunity for callback
        );
    }

    /**
     * @notice Internal function to initiate a Uniswap V3 flash swap.
     * @param opportunity The ArbitrageOpportunity struct.
     */
    function _initiateUniswapV3Flash(ArbitrageOpportunity calldata opportunity) internal {
        // Decode Uniswap V3 flashData: (address pool, uint256 amount0, uint256 amount1)
        (address poolAddr, uint256 amount0, uint256 amount1) = abi.decode(opportunity.flashData, (address, uint256, uint256));

        // Initiate Uniswap V3 flash swap
        IUniswapV3Pool(poolAddr).flash(
            address(this),
            amount0,
            amount1,
            abi.encode(opportunity) // pass the opportunity for callback
        );
    }

    // ===============================
    // 3) Flash Callbacks
    // ===============================

    /**
     * @notice Balancer flash loan callback function.
     * @dev Called by Balancer Vault in the same transaction after flashLoan.
     * @param tokens The array of tokens borrowed.
     * @param amounts The array of amounts borrowed.
     * @param feeAmounts The array of fees for each borrowed token.
     * @param userData The encoded ArbitrageOpportunity struct.
     */
    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    )
        external
        override
        whenNotPaused
    {
        require(msg.sender == address(balancerVault), "SURVIVOR17: Unauthorized Balancer caller");

        // Decode the ArbitrageOpportunity
        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));
        require(opportunity.flashSource == FlashSource.Balancer, "SURVIVOR17: Flash source mismatch");

        // Assuming single token flash loan; extend if multiple
        uint256 borrowedAmount = amounts[0];
        uint256 feeAmount = feeAmounts[0];
        uint256 totalRepayment = borrowedAmount + feeAmount;
        uint256 currentBalance = borrowedAmount;

        // Run aggregator steps
        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            uint256 amountToSwap = (step.amountIn == 0) ? currentBalance : step.amountIn;

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                amountToSwap,
                step.extraData
            );

            currentBalance = amountOut;
        }

        // Repay Balancer Vault
        require(
            tokens[0].transfer(address(balancerVault), totalRepayment),
            "SURVIVOR17: Repayment to Balancer failed"
        );

        // Transfer leftover as profit to owner
        uint256 profit = 0;
        if (currentBalance > totalRepayment) {
            profit = currentBalance - totalRepayment;
            require(
                tokens[0].transfer(owner, profit),
                "SURVIVOR17: Profit transfer failed"
            );
        }

        emit ArbitrageExecuted(
            opportunity.tokenToBorrow,
            opportunity.amountBorrowed,
            profit
        );
    }

    /**
     * @notice Uniswap V3 flash swap callback function.
     * @dev Called by Uniswap V3 pool in the same transaction after flash().
     * @param fee0 The fee owed for token0.
     * @param fee1 The fee owed for token1.
     * @param data The encoded ArbitrageOpportunity struct.
     */
    function uniswapV3FlashCallback(
        uint256 fee0,
        uint256 fee1,
        bytes calldata data
    )
        external
        override
        whenNotPaused
    {
        // Decode the ArbitrageOpportunity
        ArbitrageOpportunity memory opportunity = abi.decode(data, (ArbitrageOpportunity));
        require(opportunity.flashSource == FlashSource.UniswapV3, "SURVIVOR17: Flash source mismatch");

        // Decode flashData: (address pool, uint256 amount0, uint256 amount1)
        (address poolAddr, uint256 amount0, uint256 amount1) = abi.decode(opportunity.flashData, (address, uint256, uint256));
        require(msg.sender == poolAddr, "SURVIVOR17: Unauthorized Uniswap V3 caller");

        // Assuming borrowing token0 only; extend to handle token1 or both if needed
        uint256 borrowedAmount = amount0;
        uint256 feeAmount = fee0;
        uint256 totalRepayment = borrowedAmount + feeAmount;
        uint256 currentBalance = borrowedAmount;

        // Run aggregator steps
        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            uint256 amountToSwap = (step.amountIn == 0) ? currentBalance : step.amountIn;

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                amountToSwap,
                step.extraData
            );

            currentBalance = amountOut;
        }

        // Repay Uniswap V3 pool
        require(
            IERC20(opportunity.tokenToBorrow).transfer(msg.sender, totalRepayment),
            "SURVIVOR17: UniswapV3 repay fail"
        );

        // Transfer leftover as profit to owner
        uint256 profit = 0;
        if (currentBalance > totalRepayment) {
            profit = currentBalance - totalRepayment;
            require(
                IERC20(opportunity.tokenToBorrow).transfer(owner, profit),
                "SURVIVOR17: Profit transfer failed"
            );
        }

        emit ArbitrageExecuted(
            opportunity.tokenToBorrow,
            opportunity.amountBorrowed,
            profit
        );
    }

    // ===============================
    // 4) Internal Swap Routing
    // ===============================
    /**
     * @notice Routes to the correct DEX-specific swap logic based on 'dex' enum.
     * @param dex The DEX to use for the swap.
     * @param tokenIn The token to swap from.
     * @param tokenOut The token to swap to.
     * @param amountIn The amount of tokens to swap.
     * @param extraData DEX-specific swap parameters (e.g., paths for Uniswap V2).
     * @return amountOut The amount of tokens received from the swap.
     */
    function _swap(
        DEX dex,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        if (dex == DEX.UniswapV2) {
            amountOut = swapUniswapV2(tokenIn, tokenOut, amountIn, extraData);
        } else if (dex == DEX.SushiswapV2) {
            amountOut = swapSushiswapV2(tokenIn, tokenOut, amountIn, extraData);
        } else if (dex == DEX.UniswapV3) {
            amountOut = swapUniswapV3(tokenIn, tokenOut, amountIn, extraData);
        } else if (dex == DEX.BalancerV2) {
            amountOut = swapBalancerV2(tokenIn, tokenOut, amountIn, extraData);
        } else {
            revert("SURVIVOR17: Unsupported DEX");
        }
    }

    // ===============================
    // 5) DEX-Specific Swap Functions
    // ===============================

    /**
     * @notice Swap on Uniswap V2 using swapExactTokensForTokens.
     */
    function swapUniswapV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        address[] memory path;
        if (extraData.length == 0) {
            path = new address;
            path[0] = tokenIn;
            path[1] = tokenOut;
        } else {
            path = abi.decode(extraData, (address[]));
        }

        _safeApprove(IERC20(tokenIn), address(uniswapV2Router), amountIn);

        uint256[] memory amounts = uniswapV2Router.swapExactTokensForTokens(
            amountIn,
            0, // minOut is 0; can be set via extraData if needed
            path,
            address(this),
            block.timestamp + 1200 // deadline
        );

        amountOut = amounts[amounts.length - 1];
        emit SwapExecuted(DEX.UniswapV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Swap on Sushiswap V2 using swapExactTokensForTokens.
     */
    function swapSushiswapV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        address[] memory path;
        if (extraData.length == 0) {
            path = new address;
            path[0] = tokenIn;
            path[1] = tokenOut;
        } else {
            path = abi.decode(extraData, (address[]));
        }

        _safeApprove(IERC20(tokenIn), address(sushiswapV2Router), amountIn);

        uint256[] memory amounts = sushiswapV2Router.swapExactTokensForTokens(
            amountIn,
            0, // minOut is 0; can be set via extraData if needed
            path,
            address(this),
            block.timestamp + 1200 // deadline
        );

        amountOut = amounts[amounts.length - 1];
        emit SwapExecuted(DEX.SushiswapV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Swap on Uniswap V3 using the specified swap kind.
     */
    function swapUniswapV3(
        address tokenIn,
        address tokenOut,
        uint256 amountParam,
        bytes memory extraData
    ) internal returns (uint256 amountResult) {
        _safeApprove(IERC20(tokenIn), address(uniswapV3Router), amountParam);

        // Decode the swap kind
        UniV3SwapKind swapKind = abi.decode(extraData, (UniV3SwapKind));

        if (swapKind == UniV3SwapKind.ExactInputSingle) {
            // Decode: (UniV3SwapKind, uint24 fee, uint256 amountOutMin, uint256 deadline)
            (UniV3SwapKind sk, uint24 fee, uint256 amountOutMin, uint256 deadline) = 
                abi.decode(extraData, (UniV3SwapKind, uint24, uint256, uint256));
            require(sk == swapKind, "SURVIVOR17: mismatch EIS");

            ISwapRouter.ExactInputSingleParams memory params = ISwapRouter.ExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: fee,
                recipient: address(this),
                deadline: deadline,
                amountIn: amountParam,
                amountOutMinimum: amountOutMin,
                sqrtPriceLimitX96: 0
            });

            amountResult = uniswapV3Router.exactInputSingle(params);

        } else if (swapKind == UniV3SwapKind.ExactInputMulti) {
            // Decode: (UniV3SwapKind, bytes path, uint256 amountOutMin, uint256 deadline)
            (UniV3SwapKind sk, bytes memory path, uint256 amountOutMin, uint256 deadline) = 
                abi.decode(extraData, (UniV3SwapKind, bytes, uint256, uint256));
            require(sk == swapKind, "SURVIVOR17: mismatch EIM");

            ISwapRouter.ExactInputParams memory params = ISwapRouter.ExactInputParams({
                path: path,
                recipient: address(this),
                deadline: deadline,
                amountIn: amountParam,
                amountOutMinimum: amountOutMin
            });

            amountResult = uniswapV3Router.exactInput(params);

        } else if (swapKind == UniV3SwapKind.ExactOutputSingle) {
            // Decode: (UniV3SwapKind, uint24 fee, uint256 desiredOut, uint256 amountInMax, uint256 deadline)
            (UniV3SwapKind sk, uint24 fee, uint256 desiredOut, uint256 amountInMax, uint256 deadline) =
                abi.decode(extraData, (UniV3SwapKind, uint24, uint256, uint256, uint256));
            require(sk == swapKind, "SURVIVOR17: mismatch EOS");

            ISwapRouter.ExactOutputSingleParams memory params = ISwapRouter.ExactOutputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: fee,
                recipient: address(this),
                deadline: deadline,
                amountOut: desiredOut,
                amountInMaximum: amountInMax,
                sqrtPriceLimitX96: 0
            });

            amountResult = uniswapV3Router.exactOutputSingle(params);

        } else if (swapKind == UniV3SwapKind.ExactOutputMulti) {
            // Decode: (UniV3SwapKind, bytes path, uint256 desiredOut, uint256 amountInMax, uint256 deadline)
            (UniV3SwapKind sk, bytes memory path, uint256 desiredOut, uint256 amountInMax, uint256 deadline) =
                abi.decode(extraData, (UniV3SwapKind, bytes, uint256, uint256, uint256));
            require(sk == swapKind, "SURVIVOR17: mismatch EOM");

            ISwapRouter.ExactOutputParams memory params = ISwapRouter.ExactOutputParams({
                path: path,
                recipient: address(this),
                deadline: deadline,
                amountOut: desiredOut,
                amountInMaximum: amountInMax
            });

            amountResult = uniswapV3Router.exactOutput(params);

        } else {
            revert("SURVIVOR17: Unknown UniV3SwapKind");
        }

        emit SwapExecuted(DEX.UniswapV3, tokenIn, tokenOut, amountParam, amountResult);
    }

    /**
     * @notice Swap on Balancer V2 using single swap.
     */
    function swapBalancerV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        (
            IVault.SwapKind swapKind,
            IVault.SingleSwap memory singleSwap,
            IVault.FundManagement memory funds,
            uint256 limit,
            uint256 deadline
        ) = abi.decode(
            extraData,
            (IVault.SwapKind, IVault.SingleSwap, IVault.FundManagement, uint256, uint256)
        );

        require(singleSwap.kind == swapKind, "SURVIVOR17: mismatch balancer kind");
        singleSwap.amount = amountIn;

        _safeApprove(IERC20(tokenIn), address(balancerVault), amountIn);

        amountOut = balancerVault.swap(
            singleSwap,
            funds,
            limit,
            deadline
        );

        emit SwapExecuted(DEX.BalancerV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    // ===============================
    // Utility Approve
    // ===============================
    /**
     * @notice Safely approves tokens for spending (resets to zero first if needed).
     * @param token The ERC20 token to approve.
     * @param spender The address allowed to spend tokens.
     * @param amount The approval amount.
     */
    function _safeApprove(
        IERC20 token,
        address spender,
        uint256 amount
    ) internal {
        uint256 currentAllowance = token.allowance(address(this), spender);
        if (currentAllowance < amount) {
            if (currentAllowance > 0) {
                require(token.approve(spender, 0), "SURVIVOR17: reset failed");
            }
            require(token.approve(spender, amount), "SURVIVOR17: approve failed");
        }
    }

    // ===============================
    // Uniswap V3 FlashSwap Logic
    // ===============================

    /**
     * @notice External function to trigger a Uniswap V3 flash swap.
     * @dev 'poolAddr' is the Uniswap V3 pool from which we borrow tokens,
     *      'amount0'/'amount1' define how many token0/token1 to borrow,
     *      'callbackData' encodes the ArbitrageOpportunity.
     * @param poolAddr The address of the Uniswap V3 pool.
     * @param amount0 The amount of token0 to borrow.
     * @param amount1 The amount of token1 to borrow.
     * @param callbackData The encoded ArbitrageOpportunity.
     */
    function executeV3FlashSwap(
        address poolAddr,
        uint256 amount0,
        uint256 amount1,
        bytes calldata callbackData
    )
        external
        onlyOwner
        whenNotPaused
    {
        IUniswapV3Pool(poolAddr).flash(
            address(this),
            amount0,
            amount1,
            callbackData
        );
    }

    /**
     * @notice Uniswap V3 flash swap callback function.
     * @dev Called by Uniswap V3 pool in the same transaction after flash().
     * @param fee0 The fee owed for token0.
     * @param fee1 The fee owed for token1.
     * @param data The encoded ArbitrageOpportunity struct.
     */
    function uniswapV3FlashCallback(
        uint256 fee0,
        uint256 fee1,
        bytes calldata data
    )
        external
        override
        whenNotPaused
    {
        // Decode the ArbitrageOpportunity
        ArbitrageOpportunity memory opportunity = abi.decode(data, (ArbitrageOpportunity));
        require(opportunity.flashSource == FlashSource.UniswapV3, "SURVIVOR17: Flash source mismatch");

        // Decode flashData: (address pool, uint256 amount0, uint256 amount1)
        (address poolAddr, uint256 amount0, uint256 amount1) = abi.decode(opportunity.flashData, (address, uint256, uint256));
        require(msg.sender == poolAddr, "SURVIVOR17: Unauthorized Uniswap V3 caller");

        // Assuming borrowing token0 only; extend to handle token1 or both if needed
        uint256 borrowedAmount = amount0;
        uint256 feeAmount = fee0;
        uint256 totalRepayment = borrowedAmount + feeAmount;
        uint256 currentBalance = borrowedAmount;

        // Run aggregator steps
        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            uint256 amountToSwap = (step.amountIn == 0) ? currentBalance : step.amountIn;

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                amountToSwap,
                step.extraData
            );

            currentBalance = amountOut;
        }

        // Repay Uniswap V3 pool
        require(
            IERC20(opportunity.tokenToBorrow).transfer(msg.sender, totalRepayment),
            "SURVIVOR17: UniswapV3 repay fail"
        );

        // Transfer leftover as profit to owner
        uint256 profit = 0;
        if (currentBalance > totalRepayment) {
            profit = currentBalance - totalRepayment;
            require(
                IERC20(opportunity.tokenToBorrow).transfer(owner, profit),
                "SURVIVOR17: Profit transfer failed"
            );
        }

        emit ArbitrageExecuted(
            opportunity.tokenToBorrow,
            opportunity.amountBorrowed,
            profit
        );
    }
}
