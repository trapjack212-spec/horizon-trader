// SPDX-License-Identifier: MIT
pragma solidity =0.5.16;

// Artifact linker for the Uniswap V2 factory (solc 0.5.16). Kept separate
// from src/v3/V3Artifacts.sol because a =0.7.6 file cannot import a =0.5.16
// contract. Deployed from its artifact via `vm.deployCode`; only needed
// because SwapRouter02's constructor takes a V2 factory address.
import {UniswapV2Factory} from "@uniswap/v2-core/contracts/UniswapV2Factory.sol";

contract V2Artifacts {}
