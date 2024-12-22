// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

// ===============================
// Import Statements
// ===============================

/// @notice Balancer's version of IERC20 (required by Balancer V2 architecture).
import "@balancer-labs/v2-interfaces/contracts/solidity-utils/openzeppelin/IERC20.sol";

/// @notice Core Balancer Vault interface for flash loans, swaps, and more.
import "@balancer-labs/v2-interfaces/contracts/vault/IVault.sol";

/// @notice Required interface for receiving Balancer flash loans.
import "@balancer-labs/v2-interfaces/contracts/vault/IFlashLoanRecipient.sol";

/// @notice Standard Uniswap V2 Router interface (for performing V2 swaps).
import "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

/// @notice Standard Uniswap V3 Router interface (for performing V3 swaps).
import "@uniswap/v3-periphery/contracts/interfaces/ISwapRouter.sol";

/// @notice Uniswap V3 Pool interface (for flash function).
import "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";

/// @notice Required interface for receiving Uniswap V3 flash swaps.
import "@uniswap/v3-core/contracts/interfaces/callback/IUniswapV3FlashCallback.sol";

// Removed TransferHelper.sol import as it's not being used

// ===============================
// Contract Definition
// ===============================
/**
 * @title SURVIVOR17
 * @dev Single contract embedding all DEX-specific swap logic for arbitrage.
 *      Includes flash loan functionality for Balancer V2 and Uniswap V3.
 *      Now supports:
 *       - Borrowing either token0 or token1 in Uniswap V3 flash swaps (single currentBalance).
 *       - Optional minOut for slippage checks in each swap step (if desired).
 *       - Custom userDeadline for each swap, removing hardcoded block.timestamp + 1200.
 *
 *      All advanced checks (slippage, final minProfit, etc.) must be done off-chain or via extraData.
 */
contract SURVIVOR17 is IFlashLoanRecipient, IUniswapV3FlashCallback {
    // ===============================
    // Enumerations
    // ===============================

    /// @notice Differentiates which flash loan source to use (Balancer or Uniswap V3).
    enum FlashSource {
        Balancer,
        UniswapV3
    }

    /// @notice Lists all DEX options for multi-step swaps (V2, V3, Balancer).
    enum DEX {
        UniswapV2,
        SushiswapV2,
        UniswapV3,
        BalancerV2
    }

    /// @notice Enumerations for different Uniswap V3 swap types:
    ///  - ExactInputSingle, ExactInputMulti, ExactOutputSingle, ExactOutputMulti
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
     * @param extraData Encoded data for DEX-specific parameters (e.g., paths, minOut, userDeadline, poolIds).
     */
    struct SwapStep {
        DEX dex;
        address tokenIn;
        address tokenOut;
        uint256 amountIn; 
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
        bytes flashData;      
        SwapStep[] steps;     
    }

    /**
     * @dev Structured data for Uniswap V3 swap steps to facilitate single-pass decode.
     */
    struct UniV3SwapData {
        UniV3SwapKind swapKind;  // Type of V3 swap (exact input/output, single/multi hop)
        uint24 fee;              // Pool fee tier for single-hop
        bytes path;              // Encoded multi-hop path for complex routes
        uint256 amountOutMin;    // Minimum tokens to receive on exact input
        uint256 desiredOut;      // Exact output desired
        uint256 amountInMax;     // Max input allowed on exact output
        uint256 deadline;        // Per-swap deadline for execution
    }

    // ===============================
    // State Variables
    // ===============================

    /// @notice Reference to the Balancer Vault for flash loans & swaps.
    IVault private immutable balancerVault;

    /// @notice Reference to Uniswap V2 router for V2-style swaps.
    IUniswapV2Router02 public immutable uniswapV2Router;

    /// @notice Reference to SushiSwap V2 router for V2-style swaps (on Sushiswap).
    IUniswapV2Router02 public immutable sushiswapV2Router;

    /// @notice Reference to Uniswap V3 router for V3-style swaps (on Uniswap).
    ISwapRouter public immutable uniswapV3Router;

    /// @notice Owner address with permission to run or pause arbitrage.
    address public owner;

    // ===============================
    // Events
    // ===============================
    /**
     * @dev Emitted whenever a single swap step is executed.
     * @param dex Which DEX was used for this step (UniswapV2, SushiswapV2, etc.).
     * @param tokenIn The token that was sent in to the swap.
     * @param tokenOut The token that was received from the swap.
     * @param amountIn The amount of tokenIn actually swapped.
     * @param amountOut The amount of tokenOut received from the swap.
     */
    event SwapExecuted(
        DEX indexed dex,
        address indexed tokenIn,
        address indexed tokenOut,
        uint256 amountIn,
        uint256 amountOut
    );

    /**
     * @dev Emitted after a flash loan + multi-step swap is completed.
     * @param flashSource Identifies Balancer or UniswapV3 as the flash loan source.
     * @param tokenToBorrow The token that was borrowed in the flash loan.
     * @param amountBorrowed Amount of tokens borrowed in the flash loan.
     * @param profit Final profit after repaying the flash loan (if any).
     */
    event ArbitrageExecuted(
        FlashSource indexed flashSource,
        address indexed tokenToBorrow,
        uint256 amountBorrowed,
        uint256 profit
    );

    /**
     * @dev Emitted whenever contract ownership is transferred.
     * @param previousOwner The old contract owner.
     * @param newOwner The new contract owner.
     */
    event OwnershipTransferred(
        address indexed previousOwner,
        address indexed newOwner
    );

    /**
     * @dev Emitted when tokens are withdrawn by the owner in an emergency scenario.
     * @param token The ERC20 token that was withdrawn.
     * @param to The recipient of the withdrawn tokens.
     * @param amount The amount of tokens withdrawn.
     */
    event EmergencyWithdraw(
        address indexed token,
        address indexed to,
        uint256 amount
    );

    // ===============================
    // Modifiers
    // ===============================

    /**
     * @dev Restricts function execution to the contract owner only.
     */
    modifier onlyOwner() {
        require(msg.sender == owner, "SURVIVOR17: Not owner");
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
     * @dev Ensures all addresses are nonzero to avoid misconfiguration.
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

        // Balancer Vault on mainnet
        balancerVault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8);

        // Set contract owner
        owner = _owner;

        // Store references to Uniswap V2, Sushiswap V2, and Uniswap V3 routers
        uniswapV2Router = IUniswapV2Router02(_uniswapV2Router);
        sushiswapV2Router = IUniswapV2Router02(_sushiswapV2Router);
        uniswapV3Router = ISwapRouter(_uniswapV3Router);
    }

    // ===============================
    // Ownership & Control
    // ===============================

    /**
     * @notice Transfers ownership to a new owner.
     * @param newOwner The address of the new owner.
     * @dev Emits an OwnershipTransferred event and updates the owner state variable.
     */
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "SURVIVOR17: Invalid newOwner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /**
     * @notice Withdraw tokens in an emergency scenario.
     * @param token The ERC20 token to withdraw.
     * @param to The recipient address.
     * @param amount The amount to withdraw.
     * @dev Allows the owner to withdraw tokens locked in the contract, e.g., to recover from errors.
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
    // Flash Loan Arbitrage (Balancer or UniswapV3)
    // ===============================

    /**
     * @notice Executes an arbitrage opportunity using flash loans from Balancer or Uniswap V3.
     * @param opportunity The ArbitrageOpportunity struct defining the flash source, flash parameters, and swap steps.
     * @dev Checks which flashSource is specified and calls the appropriate internal function.
     */
    function executeArbitrageOpportunity(ArbitrageOpportunity calldata opportunity)
        external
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
    // Balancer Flash Loan
    // ===============================

    /**
     * @notice Internal function to initiate a Balancer flash loan.
     * @param opportunity The ArbitrageOpportunity struct containing token and amount info.
     * @dev Decodes flashData to identify which token to borrow, then requests a flash loan from Balancer.
     */
    function _initiateBalancerFlash(ArbitrageOpportunity calldata opportunity) internal {
        (address[] memory tokenAddrs, uint256[] memory amounts) = abi.decode(
            opportunity.flashData,
            (address[], uint256[])
        );

        require(tokenAddrs.length == 1, "SURVIVOR17: Balancer single token only");
        require(amounts.length == 1, "SURVIVOR17: Mismatch array length");

        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(tokenAddrs[0]);

        balancerVault.flashLoan(
            IFlashLoanRecipient(address(this)),
            tokens,
            amounts,
            abi.encode(opportunity)
        );
    }

    /**
     * @notice Balancer flash loan callback function.
     * @dev Called by Balancer Vault in the same transaction after flashLoan is executed.
     * @param tokens The array of tokens borrowed (length=1).
     * @param amounts The array of amounts borrowed (length=1).
     * @param feeAmounts The array of fees for each borrowed token (length=1).
     * @param userData Encoded ArbitrageOpportunity struct.
     */
    function receiveFlashLoan(
        IERC20[] memory tokens,
        uint256[] memory amounts,
        uint256[] memory feeAmounts,
        bytes memory userData
    )
        external
        override
    {
        require(msg.sender == address(balancerVault), "SURVIVOR17: Unauthorized Balancer caller");
        require(tokens.length == 1 && amounts.length == 1 && feeAmounts.length == 1,
            "SURVIVOR17: Balancer single token only");

        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));
        require(opportunity.flashSource == FlashSource.Balancer, "SURVIVOR17: Flash source mismatch");

        uint256 borrowedAmount = amounts[0];
        uint256 feeAmount = feeAmounts[0];
        uint256 totalRepayment = borrowedAmount + feeAmount;
        uint256 currentBalance = borrowedAmount;

        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            uint256 amountToSwap = (step.amountIn == 0) ? currentBalance : step.amountIn;
            require(
                IERC20(step.tokenIn).balanceOf(address(this)) >= amountToSwap,
                "SURVIVOR17: Insufficient tokenIn balance"
            );

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                amountToSwap,
                step.extraData
            );
            currentBalance = amountOut;
        }

        require(tokens[0].transfer(address(balancerVault), totalRepayment),
            "SURVIVOR17: Repayment failed");

        uint256 profit = 0;
        if (currentBalance > totalRepayment) {
            profit = currentBalance - totalRepayment;
            require(tokens[0].transfer(owner, profit), "SURVIVOR17: Profit transfer failed");
        }

        emit ArbitrageExecuted(
            FlashSource.Balancer,
            address(tokens[0]),
            borrowedAmount,
            profit
        );
    }

    // ===============================
    // Uniswap V3 Flash Swap
    // ===============================

    /**
     * @notice Internal function to initiate a Uniswap V3 flash swap.
     * @param opportunity The ArbitrageOpportunity struct containing pool, amount0, and amount1 to borrow.
     */
    function _initiateUniswapV3Flash(ArbitrageOpportunity calldata opportunity) internal {
        (address poolAddr, uint256 amount0, uint256 amount1) = abi.decode(
            opportunity.flashData,
            (address, uint256, uint256)
        );

        require(poolAddr != address(0), "SURVIVOR17: Invalid pool address");
        require(amount0 > 0 || amount1 > 0, "SURVIVOR17: No token specified to borrow");

        IUniswapV3Pool(poolAddr).flash(
            address(this),
            amount0,
            amount1,
            abi.encode(opportunity)
        );
    }

    /**
     * @notice External function to trigger a Uniswap V3 flash swap directly if desired.
     * @param poolAddr The address of the Uniswap V3 pool to borrow from.
     * @param amount0 Amount of token0 to borrow.
     * @param callbackData Encoded ArbitrageOpportunity used in the callback.
     */
    function executeV3FlashSwap(
        address poolAddr,
        uint256 amount0,
        bytes calldata callbackData
    )
        external
        onlyOwner
    {
        require(poolAddr != address(0), "SURVIVOR17: Invalid pool address");
        require(amount0 > 0, "SURVIVOR17: amount0 must be > 0 for single token0 borrow");

        IUniswapV3Pool(poolAddr).flash(
            address(this),
            amount0,
            0,
            callbackData
        );
    }

    /**
     * @notice Uniswap V3 flash swap callback function.
     * @dev Called by the Uniswap V3 pool in the same transaction after flash().
     * @param fee0 The fee owed for token0.
     * @param fee1 The fee owed for token1.
     * @param data Encoded ArbitrageOpportunity struct.
     */
    function uniswapV3FlashCallback(
        uint256 fee0,
        uint256 fee1,
        bytes calldata data
    ) external override {
        ArbitrageOpportunity memory opportunity = abi.decode(data, (ArbitrageOpportunity));
        require(opportunity.flashSource == FlashSource.UniswapV3, "SURVIVOR17: Flash source mismatch");

        (address poolAddr, uint256 amount0, uint256 amount1) = abi.decode(
            opportunity.flashData,
            (address, uint256, uint256)
        );
        require(msg.sender == poolAddr, "SURVIVOR17: Unauthorized Uniswap V3 caller");

        uint256 borrowedAmount;
        uint256 feeAmount;
        address tokenToRepay;

        if (amount0 > 0) {
            borrowedAmount = amount0;
            feeAmount = fee0;
            tokenToRepay = IUniswapV3Pool(poolAddr).token0();
        } else {
            borrowedAmount = amount1;
            feeAmount = fee1;
            tokenToRepay = IUniswapV3Pool(poolAddr).token1();
        }

        uint256 totalRepayment = borrowedAmount + feeAmount;
        uint256 currentBalance = borrowedAmount;

        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            uint256 amountToSwap = (step.amountIn == 0) ? currentBalance : step.amountIn;
            require(
                IERC20(step.tokenIn).balanceOf(address(this)) >= amountToSwap,
                "SURVIVOR17: Insufficient tokenIn balance for swap"
            );

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                amountToSwap,
                step.extraData
            );
            currentBalance = amountOut;
        }

        require(
            IERC20(tokenToRepay).transfer(msg.sender, totalRepayment),
            "SURVIVOR17: UniswapV3 repay failed"
        );

        uint256 profit = 0;
        if (currentBalance > totalRepayment) {
            profit = currentBalance - totalRepayment;
            require(
                IERC20(tokenToRepay).transfer(owner, profit),
                "SURVIVOR17: Profit transfer failed"
            );
        }

        emit ArbitrageExecuted(
            FlashSource.UniswapV3,
            tokenToRepay,
            borrowedAmount,
            profit
        );
    }

    // ===============================
    // Aggregator Swap Routing
    // ===============================
    /**
     * @notice Routes a swap to the appropriate DEX-specific function.
     * @param dex The DEX to use for the swap (UniswapV2, SushiswapV2, etc.).
     * @param tokenIn The token being swapped in.
     * @param tokenOut The token to receive.
     * @param amountIn The input token amount.
     * @param extraData Encoded data for the specific DEX (like paths, minOut, deadline, etc.).
     * @return amountOut The number of tokens out after the swap.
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
    // DEX-Specific Swap Functions
    // ===============================

    /**
     * @notice Swap on Uniswap V2 using swapExactTokensForTokens.
     * @dev Uses the path (tokenIn -> ... -> tokenOut), along with minOut and userDeadline if provided.
     * @param tokenIn The token swapped from.
     * @param tokenOut The token swapped to.
     * @param amountIn Amount of tokenIn to swap.
     * @param extraData Encoded as (address[] path, uint256 minOut, uint256 userDeadline).
     * @return amountOut The final amount of tokenOut received.
     */
    function swapUniswapV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        address[] memory path;
        uint256 minOut = 0;
        uint256 userDeadline = block.timestamp + 1200; // default fallback

        if (extraData.length > 0) {
            (path, minOut, userDeadline) = abi.decode(extraData, (address[], uint256, uint256));
        } else {
            // If no path is provided, do direct tokenIn -> tokenOut with a 2-element path
            path = new address[](2);
            path[0] = tokenIn;
            path[1] = tokenOut;
        }

        _safeApprove(IERC20(tokenIn), address(uniswapV2Router), amountIn);

        uint256[] memory amounts = uniswapV2Router.swapExactTokensForTokens(
            amountIn,
            minOut,
            path,
            address(this),
            userDeadline
        );

        amountOut = amounts[amounts.length - 1];

        emit SwapExecuted(DEX.UniswapV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Swap on Sushiswap V2 using swapExactTokensForTokens.
     * @dev Same pattern as Uniswap V2, but with the Sushi router and possibly different liquidity pools.
     * @param tokenIn The token swapped from.
     * @param tokenOut The token swapped to.
     * @param amountIn Amount of tokenIn to swap.
     * @param extraData Encoded as (address[] path, uint256 minOut, uint256 userDeadline).
     * @return amountOut The final amount of tokenOut received.
     */
    function swapSushiswapV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        address[] memory path;
        uint256 minOut = 0;
        uint256 userDeadline = block.timestamp + 1200; // default fallback

        if (extraData.length > 0) {
            (path, minOut, userDeadline) = abi.decode(extraData, (address[], uint256, uint256));
        } else {
            // If no path is provided, do direct tokenIn -> tokenOut
            path = new address[](2);
            path[0] = tokenIn;
            path[1] = tokenOut;
        }

        _safeApprove(IERC20(tokenIn), address(sushiswapV2Router), amountIn);

        uint256[] memory amounts = sushiswapV2Router.swapExactTokensForTokens(
            amountIn,
            minOut,
            path,
            address(this),
            userDeadline
        );

        amountOut = amounts[amounts.length - 1];

        emit SwapExecuted(DEX.SushiswapV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Swap on Uniswap V3 using various swap kinds (exact input/output, single/multi hop).
     * @dev Decodes UniV3SwapData to determine the exact swap function on the ISwapRouter.
     * @param tokenIn The token swapped from.
     * @param tokenOut The token swapped to.
     * @param amountParam The primary amount param (could be amountIn or amountOutMax).
     * @param extraData Encoded UniV3SwapData struct.
     * @return amountResult The final output or input used based on the swap type.
     */
    function swapUniswapV3(
        address tokenIn,
        address tokenOut,
        uint256 amountParam,
        bytes memory extraData
    ) internal returns (uint256 amountResult) {
        _safeApprove(IERC20(tokenIn), address(uniswapV3Router), amountParam);

        UniV3SwapData memory swapData = abi.decode(extraData, (UniV3SwapData));

        if (swapData.swapKind == UniV3SwapKind.ExactInputSingle) {
            ISwapRouter.ExactInputSingleParams memory params = ISwapRouter.ExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: swapData.fee,
                recipient: address(this),
                deadline: swapData.deadline,
                amountIn: amountParam,
                amountOutMinimum: swapData.amountOutMin,
                sqrtPriceLimitX96: 0
            });

            amountResult = uniswapV3Router.exactInputSingle(params);

        } else if (swapData.swapKind == UniV3SwapKind.ExactInputMulti) {
            ISwapRouter.ExactInputParams memory params = ISwapRouter.ExactInputParams({
                path: swapData.path,
                recipient: address(this),
                deadline: swapData.deadline,
                amountIn: amountParam,
                amountOutMinimum: swapData.amountOutMin
            });

            amountResult = uniswapV3Router.exactInput(params);

        } else if (swapData.swapKind == UniV3SwapKind.ExactOutputSingle) {
            ISwapRouter.ExactOutputSingleParams memory params = ISwapRouter.ExactOutputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: swapData.fee,
                recipient: address(this),
                deadline: swapData.deadline,
                amountOut: swapData.desiredOut,
                amountInMaximum: swapData.amountInMax,
                sqrtPriceLimitX96: 0
            });

            amountResult = uniswapV3Router.exactOutputSingle(params);

        } else if (swapData.swapKind == UniV3SwapKind.ExactOutputMulti) {
            ISwapRouter.ExactOutputParams memory params = ISwapRouter.ExactOutputParams({
                path: swapData.path,
                recipient: address(this),
                deadline: swapData.deadline,
                amountOut: swapData.desiredOut,
                amountInMaximum: swapData.amountInMax
            });

            amountResult = uniswapV3Router.exactOutput(params);

        } else {
            revert("SURVIVOR17: Unknown UniV3SwapKind");
        }

        emit SwapExecuted(DEX.UniswapV3, tokenIn, tokenOut, amountParam, amountResult);
    }

    /**
     * @notice Swap on Balancer V2 using singleSwap.
     * @dev Decodes the needed parameters (swapKind, singleSwap, fundManagement, limit, deadline) from extraData.
     * @param tokenIn The token swapped from.
     * @param tokenOut The token swapped to.
     * @param amountIn The amount of tokenIn to swap.
     * @param extraData Encoded Balancer swap parameters.
     * @return amountOut The final output amount after the swap.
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
    // Utility
    // ===============================
    /**
     * @notice Safely approves tokens for spending (resets to zero first if needed).
     * @param token The ERC20 token to approve.
     * @param spender The address allowed to spend tokens.
     * @param amount The approval amount.
     * @dev Helps avoid nonzero allowance issues. Checks currentAllowance and resets if needed.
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
    // Batch Approvals
    // ===============================

    /**
     * @dev Data structure for batch approvals.
     *      Each entry has the token to be approved and the spender (router, vault, etc.).
     */
    struct BatchApproval {
        address token;
        address spender;
    }

    /**
     * @notice One-time (or repeated) batch approval setting each token's allowance to max if not already large enough.
     * @param approvals Array of BatchApproval structs, each containing {token, spender}.
     * @dev This function is external and requires onlyOwner.
     */
    function batchSetMaxApprovals(BatchApproval[] calldata approvals) external onlyOwner {
        for (uint256 i = 0; i < approvals.length; i++) {
            IERC20 tokenContract = IERC20(approvals[i].token);
            address spender = approvals[i].spender;

            uint256 currentAllowance = tokenContract.allowance(address(this), spender);

            // If it's already near-infinite, skip. Otherwise, set to max.
            if (currentAllowance < type(uint256).max) {
                if (currentAllowance > 0) {
                    require(tokenContract.approve(spender, 0), "SURVIVOR17: reset failed");
                }
                require(tokenContract.approve(spender, type(uint256).max), "SURVIVOR17: approve failed");
            }
        }
    }
}
