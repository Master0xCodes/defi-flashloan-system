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

    // Sub-enum for Uniswap V3 Swap modes
    enum UniV3SwapKind {
        ExactInputSingle,   // 0
        ExactInputMulti,    // 1
        ExactOutputSingle,  // 2
        ExactOutputMulti    // 3
    }

    // ===============================
    // Struct Definitions
    // ===============================
    struct SwapStep {
        DEX dex;
        address tokenIn;
        address tokenOut;
        uint256 amountIn; // If 0 => use currentBalance
        bytes extraData;
    }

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

        balancerVault = IVault(0xBA12222222228d8Ba445958a75a0704d566BF2C8); 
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
        require(newOwner != address(0), "SURVIVOR17: Invalid newOwner");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit ContractPaused(_paused);
    }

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

        ArbitrageOpportunity memory opportunity = abi.decode(userData, (ArbitrageOpportunity));
        uint256 totalRepayment = amounts[0] + feeAmounts[0];
        uint256 currentBalance = amounts[0];

        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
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

        require(
            tokens[0].transfer(address(balancerVault), totalRepayment),
            "SURVIVOR17: Repayment failed"
        );

        uint256 profit = currentBalance - totalRepayment;
        require(
            tokens[0].transfer(owner, profit),
            "SURVIVOR17: Profit transfer failed"
        );

        emit ArbitrageExecuted(opportunity.tokenToBorrow, opportunity.amountBorrowed, profit);
    }

    // ===============================
    // Internal Swap Routing
    // ===============================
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

    function swapUniswapV2(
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

        _safeApprove(IERC20(tokenIn), address(uniswapV2Router), amountIn);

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
        emit SwapExecuted(DEX.SushiswapV2, tokenIn, tokenOut, amountIn, amountOut);
    }

    /**
     * @notice Single internal function to handle all four Uniswap V3 swap modes, 
     *         decoding extraData fully for each branch.
     */
    function swapUniswapV3(
        address tokenIn,
        address tokenOut,
        uint256 amountParam,
        bytes memory extraData
    ) internal returns (uint256 amountResult) {
        _safeApprove(IERC20(tokenIn), address(uniswapV3Router), amountParam);

        // Decode only the swapKind first
        UniV3SwapKind swapKind = abi.decode(extraData, (UniV3SwapKind));

        if (swapKind == UniV3SwapKind.ExactInputSingle) {
            // (UniV3SwapKind swapKind, uint24 fee, uint256 amountOutMin, uint256 deadline)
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
            // (UniV3SwapKind swapKind, bytes path, uint256 amountOutMin, uint256 deadline)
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
            // (UniV3SwapKind swapKind, uint24 fee, uint256 desiredOut, uint256 amountInMax, uint256 deadline)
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
            // (UniV3SwapKind swapKind, bytes path, uint256 desiredOut, uint256 amountInMax, uint256 deadline)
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

        require(singleSwap.kind == swapKind, "SURVIVOR17: mismatch Balancer");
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

    function uniswapV3FlashCallback(
        uint256 fee0,
        uint256 fee1,
        bytes calldata data
    ) external override {
        // decode ArbitrageOpportunity
        ArbitrageOpportunity memory opportunity = abi.decode(data, (ArbitrageOpportunity));

        uint256 totalRepayment = opportunity.amountBorrowed + fee0;
        uint256 currentBalance = opportunity.amountBorrowed;

        for (uint256 i = 0; i < opportunity.steps.length; i++) {
            SwapStep memory step = opportunity.steps[i];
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

        require(
            IERC20(opportunity.tokenToBorrow).transfer(msg.sender, totalRepayment),
            "SURVIVOR17: repay fail"
        );

        uint256 profit = currentBalance - totalRepayment;
        require(
            IERC20(opportunity.tokenToBorrow).transfer(owner, profit),
            "SURVIVOR17: profit fail"
        );

        emit ArbitrageExecuted(opportunity.tokenToBorrow, opportunity.amountBorrowed, profit);
    }
}
