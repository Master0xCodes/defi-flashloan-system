# Contracts Archive

This directory contains every iteration of every smart contract across all 3 phases of the DeFi flash loan system — 21 Solidity files in total.

The deployed/production versions live in the individual phase repositories. This archive is the complete reference, preserving intermediate iterations that show how the architecture evolved.

## Directory Structure

### `01-flarbtest-era/` — 9 files

The FLARBTEST series: 8 iterations of learning Solidity through progressive refinement, plus the final deployed contract. Starts at 126 lines (basic Balancer flash loan + two V2 swaps) and explores pausability, error handling, slippage protection, reentrancy guards, custom errors, delayed execution, and gas-optimized approvals — before stripping back down to a clean deployment version.

- `FLARBTEST2.sol` through `FLARBTEST8.sol` — iterative development
- `FLARB8DPLY.sol` — deployment-ready version
- `OptimizedArbitrage_DEPLOYED.sol` — verified mainnet contract

### `02-bossfl-family/` — 3 files

The BOSSFL production contracts. Built from scratch (not derived from FLARBTEST) with production-grade features: the `ArbitrageOpportunity` struct pattern, `_safeApprove`, gas price validation, and comprehensive parameter checking.

- `BOSSFL.sol` — focused MVP (123 lines)
- `THEFINALBOSSFL.sol` — expanded with gas awareness (295 lines)
- `FINALBOSSFL.sol` — hardened with full validation suite (347 lines)

### `03-17-series/` — 3 main files + 6 evolution files

The 17 Series modular contracts. Introduced the `DEX` enum, `SwapStep[]` configurable routing, and dual flash loan sources (Balancer V2 + Uniswap V3).

- `LIBERATOR17.sol` — transitional contract bridging BOSSFL and 17 Series (367 lines)
- `SURVIVOR17.sol` — dual flash source architecture (557 lines)
- `DEFIARB17.sol` — gas-optimized final form (813 lines)

The `evolution/` subfolder contains 6 intermediate SURVIVOR17 iterations showing the progression from early experiments to the deployed version:
- `coolbeans.sol` — first SURVIVOR17 draft with DEX enum and SwapStep pattern
- `almost.sol` — added FlashSource enum and UniV3SwapKind
- `TEST 2.sol` — added UniV3SwapKind without FlashSource
- `brussin.sol` — combined FlashSource + TransferHelper
- `Flashenums.sol` — finalized enum-based dispatch, removed TransferHelper
- `Closer.sol` — renamed to DEFIARB17, became the precursor to the deployed version
