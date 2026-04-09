# DeFi Flash Loan System

An automated flash loan arbitrage system built across 3 architectural phases over 18 months, with 6 smart contracts deployed to Ethereum mainnet.

## At a Glance

- **6 mainnet smart contract deployments** between mid-2024 and January 2025
- **14+ contract iterations** across 3 architectural generations
- **4 distinct bot architectures** (WebSocket, block listener, 0x aggregator, multicall)
- **Full pipeline:** price discovery → opportunity detection → flash loan execution → profit settlement
- **Deployer wallet:** [`0xF4823Bb7781a7C131612a8887Ab5100d824727E4`](https://etherscan.io/address/0xF4823Bb7781a7C131612a8887Ab5100d824727E4)
- **Verified contract source:** OptimizedArbitrage (FLARBV1.0) at [`0x468a785aa0f4f23aab8fc76a4ece08be6a9e8edf`](https://etherscan.io/address/0x468a785aa0f4f23aab8fc76a4ece08be6a9e8edf)

## The 3 Phases

### Phase 1: Foundation (Late 2023 – Mid 2024)

Learned Solidity by iterating 8 times on the FLARBTEST series. Started with a 126-line basic arbitrage contract and refined it through increasingly ambitious versions — adding pausability, try/catch error handling, slippage protection, reentrancy guards, custom errors, and gas-optimized approval patterns. Then stripped it all back down for deployment. The final OptimizedArbitrage contract was deployed and verified on Etherscan.

→ [defi-flash-arbitrage](https://github.com/Master0xCodes/defi-flash-arbitrage)

### Phase 2: Production (October – November 2024)

Built the BOSSFL contract family from scratch with a production-first mindset and developed 4 parallel bot architectures to find the best execution strategy. Three mainnet deployments in 6 weeks, including a bug-fix redeployment of THEFINALBOSSFL. This phase proved I could ship to mainnet reliably and taught me that the bot architecture matters as much as the contract.

→ [defi-arbitrage-bots](https://github.com/Master0xCodes/defi-arbitrage-bots)

### Phase 3: Modular (January 2025)

Separated concerns into standalone scanners and executors. SURVIVOR17 introduced dual flash loan sources (Balancer V2 + Uniswap V3) and the configurable `SwapStep[]` routing pattern. DEFIARB17 took that further with a `FlashSource` enum, `UniV3SwapData` struct, batch approvals, and ~61% gas reduction over SURVIVOR17.

→ [defi-scanner-toolkit](https://github.com/Master0xCodes/defi-scanner-toolkit)

## Contracts Archive

The `contracts-archive/` directory contains the complete iteration history of every contract across all 3 phases — 21 Solidity files organized by generation. This includes every intermediate version, from the earliest FLARBTEST2 through the final DEFIARB17. See [contracts-archive/README.md](contracts-archive/README.md) for the full breakdown.

## Why This Repo Exists

I built 3 separate repositories for the 3 phases of this system. This repo ties them together — providing the overarching story, architecture documentation, deployment records, and a complete archive of every contract iteration. Start here to understand the system, then dive into the individual phase repos for the code.

## Tech Stack

- **Smart Contracts:** Solidity 0.8.x
- **Development:** Hardhat, Remix IDE
- **Scripting:** Ethers.js, TypeScript, JavaScript
- **DeFi Protocols:** Balancer V2, Uniswap V2/V3, SushiSwap, 0x Protocol
- **Infrastructure:** Ethereum mainnet, Alchemy/Infura RPC

## Author

Isaac Paine | Charlotte, NC | isaacincorporated@gmail.com
