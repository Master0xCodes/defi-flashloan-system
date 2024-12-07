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

// NEW: Minimal Uniswap V3 core imports for flash swaps
import "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import "@uniswap/v3-core/contracts/interfaces/callback/IUniswapV3FlashCallback.sol";

/**
 * @title SURVIVOR17
 * @dev Single contract embedding all DEX-specific swap logic for arbitrage.
 *      No on-chain gas checks, no slippage checks, no min amounts.
 *      All advanced checks must be done off-chain (e.g., via callStatic).
 */
contract SURVIVOR17 is IFlashLoanRecipient, IUniswapV3FlashCallback {
    // ===============================
    // Enumerations
    // ===============================
    enum DEX {
        UniswapV2,
        SushiswapV2,
        UniswapV3,
        BalancerV2
    }

    // ===============================
    // Struct Definitions
    // ===============================
    /**
     * @dev SwapStep defines a single swap in the multi-step arbitrage route.
     * @param dex Which DEX to use (UniswapV2, SushiswapV2, UniswapV3, BalancerV2).
     * @param tokenIn The token you are swapping from.
     * @param tokenOut The token you are swapping to.
     * @param amountIn How many tokens to swap. If 0, interpret as "use currentBalance".
     * @param extraData Encoded data for multi-hop or DEX-specific parameters.
     */
    struct SwapStep {
        DEX dex;
        address tokenIn;
        address tokenOut;
        uint256 amountIn; // 0 => use currentBalance
        bytes extraData;
    }

    /**
     * @dev ArbitrageOpportunity configures the entire flash-loan + multi-step route.
     * @param tokenToBorrow The token borrowed from Balancer.
     * @param amountBorrowed How many tokens to borrow.
     * @param steps The list of SwapSteps to run in order.
     */
    struct ArbitrageOpportunity {
        address tokenToBorrow;
        uint256 amountBorrowed;
        SwapStep[] steps;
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
        require(_owner != address(0), "SURVIVOR17: Invalid owner address");
        require(
            _uniswapV2Router != address(0) &&
            _sushiswapV2Router != address(0) &&
            _uniswapV3Router != address(0),
            "SURVIVOR17: Invalid router address"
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
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "SURVIVOR17: Invalid new owner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit ContractPaused(_paused);
    }

    /**
     * @notice Withdraw tokens in an emergency.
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
    // Flash Loan Arbitrage (Balancer)
    // ===============================

    /**
     * @notice Initiates the Balancer flash loan plus multi-DEX swap steps.
     * @param opportunity The ArbitrageOpportunity struct with all route details.
     */
    function executeArbitrage(ArbitrageOpportunity calldata opportunity)
        external
        whenNotPaused
        onlyOwner
    {
        IERC20[] memory tokens = new IERC20[](1);
        tokens[0] = IERC20(opportunity.tokenToBorrow);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = opportunity.amountBorrowed;

        balancerVault.flashLoan(
            IFlashLoanRecipient(address(this)),
            tokens,
            amounts,
            abi.encode(opportunity)
        );
    }

    /**
     * @notice Balancer flash loan callback function.
     * @dev Called by Balancer Vault after the loan is granted.
     *
     * FIX #1: Removed `onlyOwner` so Balancer Vault can call this callback without reverting.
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
        require(msg.sender == address(balancerVault), "SURVIVOR17: Unauthorized flash loan caller");

        // Decode the ArbitrageOpportunity
        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));

        // totalRepayment = borrowed + fee
        uint256 totalRepayment = amounts[0] + feeAmounts[0];

        // Start with borrowed tokens
        uint256 currentBalance = amounts[0];

        // Iterate over each swap step
        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            // if step.amountIn == 0 => use currentBalance
            uint256 tokensToSwap = (step.amountIn == 0)
                ? currentBalance
                : step.amountIn;

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                tokensToSwap,
                step.extraData
            );

            currentBalance = amountOut;
        }

        // Repay Balancer
        require(
            tokens[0].transfer(address(balancerVault), totalRepayment),
            "SURVIVOR17: Repayment failed"
        );

        // leftover is profit
        uint256 profit = currentBalance - totalRepayment;
        require(
            tokens[0].transfer(owner, profit),
            "SURVIVOR17: Profit transfer failed"
        );

        emit ArbitrageExecuted(
            opportunity.tokenToBorrow,
            opportunity.amountBorrowed,
            profit
        );
    }

    // ===============================
    // Internal Swap Routing
    // ===============================

    /**
     * @notice Routes to the correct DEX swap function based on the 'dex' enum.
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
     * @notice Swaps tokens on Uniswap V2.
     * @param extraData Optionally encodes an address[] path if multi-hop is desired.
     */
    function swapUniswapV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        address[] memory path;
        if (extraData.length == 0) {
            // Single-hop
            path = new address[](2);
            path[0] = tokenIn;
            path[1] = tokenOut;
        } else {
            // Decode multi-hop path
            path = abi.decode(extraData, (address[]));
        }

        // Approve
        _safeApprove(IERC20(tokenIn), address(uniswapV2Router), amountIn);

        // swapExactTokensForTokens with minOut=0 => no on-chain slippage check
        uint256[] memory amounts = uniswapV2Router.swapExactTokensForTokens(
            amountIn,
            0,
            path,
            address(this),
            block.timestamp + 1200
        );

        amountOut = amounts[amounts.length - 1];

        emit SwapExecuted(DEX.UniswapV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Swaps tokens on SushiSwap V2 (same interface as Uniswap V2).
     */
    function swapSushiswapV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        address[] memory path;
        if (extraData.length == 0) {
            path = new address[](2);
            path[0] = tokenIn;
            path[1] = tokenOut;
        } else {
            path = abi.decode(extraData, (address[]));
        }

        _safeApprove(IERC20(tokenIn), address(sushiswapV2Router), amountIn);

        uint256[] memory amounts = sushiswapV2Router.swapExactTokensForTokens(
            amountIn,
            0,
            path,
            address(this),
            block.timestamp + 1200
        );

        amountOut = amounts[amounts.length - 1];

        emit SwapExecuted(
            DEX.SushiswapV2,
            tokenIn,
            tokenOut,
            amountIn,
            amountOut
        );
    }

    /**
     * @notice Swaps tokens on Uniswap V3.
     * @dev If extraData is 3 bytes, decode single uint24 fee => single-hop.
     *      Otherwise treat it as a multi-hop path in 'exactInput'.
     */
    function swapUniswapV3(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        _safeApprove(IERC20(tokenIn), address(uniswapV3Router), amountIn);

        if (extraData.length == 3) {
            // single-hop fee
            uint24 fee = abi.decode(extraData, (uint24));
            ISwapRouter.ExactInputSingleParams memory params = ISwapRouter
                .ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: tokenOut,
                    fee: fee,
                    recipient: address(this),
                    deadline: block.timestamp + 1200,
                    amountIn: amountIn,
                    amountOutMinimum: 0,
                    sqrtPriceLimitX96: 0
                });

            amountOut = uniswapV3Router.exactInputSingle(params);
        } else {
            // multi-hop path
            bytes memory path = extraData; // entire bytes path
            ISwapRouter.ExactInputParams memory params = ISwapRouter
                .ExactInputParams({
                    path: path,
                    recipient: address(this),
                    deadline: block.timestamp + 1200,
                    amountIn: amountIn,
                    amountOutMinimum: 0
                });

            amountOut = uniswapV3Router.exactInput(params);
        }

        emit SwapExecuted(DEX.UniswapV3, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Swaps tokens on Balancer V2.
     * @dev extraData expected to encode (SwapKind, SingleSwap, FundManagement).
     */
    function swapBalancerV2(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bytes memory extraData
    ) internal returns (uint256 amountOut) {
        (
            IVault.SwapKind kind,
            IVault.SingleSwap memory singleSwap,
            IVault.FundManagement memory funds
        ) = abi.decode(
                extraData,
                (IVault.SwapKind, IVault.SingleSwap, IVault.FundManagement)
            );

        // Override singleSwap.amount with our 'amountIn'
        singleSwap.amount = amountIn;

        _safeApprove(IERC20(tokenIn), address(balancerVault), amountIn);

        // pass 0 as limit => no revert if final output is lower
        amountOut = balancerVault.swap(
            singleSwap,
            funds,
            0,
            block.timestamp + 1200
        );

        emit SwapExecuted(
            DEX.BalancerV2,
            tokenIn,
            tokenOut,
            amountIn,
            amountOut
        );
    }

    // ===============================
    // Utility
    // ===============================

    /**
     * @notice Safely approves tokens for spending (resets to zero first if needed).
     */
    function _safeApprove(
        IERC20 token,
        address spender,
        uint256 amount
    ) internal {
        uint256 currentAllowance = token.allowance(address(this), spender);
        if (currentAllowance < amount) {
            if (currentAllowance > 0) {
                require(
                    token.approve(spender, 0),
                    "SURVIVOR17: Approve reset failed"
                );
            }
            require(
                token.approve(spender, type(uint256).max),
                "SURVIVOR17: Approve failed"
            );
        }
    }

    // ===============================
    // NEW: Uniswap V3 FlashSwap Functionality
    // ===============================

    /**
     * @notice The external function to trigger a Uniswap V3 flash swap.
     * @dev 'poolAddr' is the Uniswap V3 pool from which we borrow tokens,
     *      'amount0'/'amount1' define how many token0/token1 to borrow,
     *      'callbackData' is passed to the flash callback for route logic (incl. _swap calls).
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
        _flashSwapUniswapV3(poolAddr, amount0, amount1, callbackData);
    }

    /**
     * @notice Internal function that calls 'pool.flash(...)'.
     *         This is the actual "5th separate internal function" for Uniswap V3 flash swaps.
     */
    function _flashSwapUniswapV3(
        address poolAddr,
        uint256 amount0,
        uint256 amount1,
        bytes memory callbackData
    ) internal {
        IUniswapV3Pool(poolAddr).flash(
            address(this),
            amount0,
            amount1,
            callbackData
        );
    }

    /**
     * @notice Required Uniswap V3 flash callback. 
     *         This is where you decode 'data' and optionally do on-chain trades using _swap(...).
     *
     * FIX #2: Implement the actual logic for repaying (borrowed + fee) and doing any swaps.
     *         We'll decode the same ArbitrageOpportunity struct from `data`, then replicate
     *         the same approach as in receiveFlashLoan().
     */
    function uniswapV3FlashCallback(
        uint256 fee0,
        uint256 fee1,
        bytes calldata data
    ) external override {
        // Decode the ArbitrageOpportunity from `data`:
        ArbitrageOpportunity memory opportunity = abi.decode(data, (ArbitrageOpportunity));

        // We'll assume we borrowed `opportunity.amountBorrowed` of `opportunity.tokenToBorrow`
        // as token0 (i.e. amount0 > 0, amount1=0). If you borrowed token1, you'd adjust accordingly.

        // totalRepayment = borrowed + fee0
        // (assuming only borrowing token0)
        uint256 totalRepayment = opportunity.amountBorrowed + fee0;

        // Start with borrowed tokens
        uint256 currentBalance = opportunity.amountBorrowed;

        // Perform the same multi-step swap logic
        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
            // if step.amountIn == 0 => use currentBalance
            uint256 tokensToSwap = (step.amountIn == 0)
                ? currentBalance
                : step.amountIn;

            uint256 amountOut = _swap(
                step.dex,
                step.tokenIn,
                step.tokenOut,
                tokensToSwap,
                step.extraData
            );

            currentBalance = amountOut;
        }

        // Repay the pool
        require(
            IERC20(opportunity.tokenToBorrow).transfer(msg.sender, totalRepayment),
            "SURVIVOR17: UniswapV3 repay failed"
        );

        // leftover => profit
        uint256 profit = currentBalance - totalRepayment;
        require(
            IERC20(opportunity.tokenToBorrow).transfer(owner, profit),
            "SURVIVOR17: Profit transfer failed"
        );

        emit ArbitrageExecuted(
            opportunity.tokenToBorrow,
            opportunity.amountBorrowed,
            profit
        );
    }
}
