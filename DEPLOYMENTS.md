# Ethereum Mainnet Deployments

**Deployer wallet:** [`0xF4823Bb7781a7C131612a8887Ab5100d824727E4`](https://etherscan.io/address/0xF4823Bb7781a7C131612a8887Ab5100d824727E4)

## Deployment History

| # | Generation | Contract | Address | Date | Gas Cost | Notes |
|---|-----------|----------|---------|------|----------|-------|
| 1 | FLARBTEST | OptimizedArbitrage (FLARBV1.0) | [`0x468a785a...6a9e8edf`](https://etherscan.io/address/0x468a785aa0f4f23aab8fc76a4ece08be6a9e8edf) | Mid 2024 | — | Verified on Etherscan |
| 2 | BOSSFL | BOSSFL | [`0x5d22Dc33...19D7744`](https://etherscan.io/address/0x5d22Dc33F35EFE669902fc3a2ccaA358f19D7744) | Oct 5, 2024 | 0.00565 ETH | Clean MVP |
| 3 | BOSSFL | THEFINALBOSSFL v1 | [`0x9069F608...f820A2`](https://etherscan.io/address/0x9069F608D8Dc4A705C4654e254d4fBBbA0f820A2) | Oct 26, 2024 | 0.02819 ETH | Largest deployment |
| 4 | BOSSFL | THEFINALBOSSFL v2 | [`0x10dFd68B...413Fe`](https://etherscan.io/address/0x10dFd68Bc49ED10242EE756E63C2a4ebF5a413Fe) | Nov 8, 2024 | 0.02520 ETH | Bug fix redeployment |
| 5 | 17 Series | SURVIVOR17 | [`0x7388814d...6bc52`](https://etherscan.io/address/0x7388814d7A6B022cE4354a75DA9B7E24bDA6bc52) | Jan 7, 2025 | 0.01454 ETH | Dual flash sources |
| 6 | 17 Series | DEFIARB17 | [`0x94A0E702...c4a1`](https://etherscan.io/address/0x94A0E7022e0594B7d99979997deeB8F0C74fc4a1) | Jan 14, 2025 | 0.00565 ETH | Gas-optimized |

## Gas Optimization Story

The deployment gas costs tell a clear story about architectural learning:

- **BOSSFL (Oct 5):** 0.00565 ETH — a focused 123-line MVP. Only two swap functions, no validation, no modifiers beyond a manual `owner` check. Minimal bytecode.

- **THEFINALBOSSFL v1 (Oct 26):** 0.02819 ETH — the most expensive deployment. 295 lines with a massive `ArbitrageOpportunity` struct (16 fields), reentrancy guard, pause mechanism, gas price calculations using `block.basefee`, and the `_safeApprove` pattern. All those features cost gas to deploy.

- **THEFINALBOSSFL v2 (Nov 8):** 0.02520 ETH — slightly cheaper than v1 due to minor optimizations in the bug fix, but still heavy because the architecture was the same.

- **SURVIVOR17 (Jan 7):** 0.01454 ETH — despite being 557 lines and adding Uniswap V3 support (both V3 swaps and V3 flash loans), the deployment cost dropped almost 50% from THEFINALBOSSFL. The key: I stripped out all on-chain validation (gas price checks, profitability checks, deadline enforcement) and moved it off-chain into `callStatic` dry runs. The contract became a pure executor.

- **DEFIARB17 (Jan 14):** 0.00565 ETH — back to BOSSFL-level gas costs despite being 813 lines (the longest contract). How? I removed the `paused` state variable (and its modifier), removed the reentrancy guard, and relied entirely on off-chain simulation for safety. The `FlashSource` enum and `UniV3SwapData` struct added complexity to the source code but compiled to tight bytecode because enums are just uint8s and the routing is a simple if/else chain.

The progression from 0.02819 ETH to 0.00565 ETH represents a ~61% reduction in deployment gas. The lesson: on-chain validation is expensive to deploy and often redundant when you have reliable off-chain simulation. Move checks to where they're cheap (your bot's callStatic), keep the contract as a lean executor.
