// SPDX-License-Identifier: MIT
pragma solidity =0.7.6;

// Artifact linker: this file exists only so `forge build` compiles the
// canonical Uniswap V3 (solc 0.7.6) contracts and emits their artifacts.
// Nothing here is imported by the 0.8.x vault or scripts — the deploy script
// deploys them from the artifacts via `vm.deployCode`, because a 0.8.x file
// cannot import a =0.7.6 contract.
import {UniswapV3Factory} from "@uniswap/v3-core/contracts/UniswapV3Factory.sol";
import {QuoterV2} from "@uniswap/v3-periphery/contracts/lens/QuoterV2.sol";
import {SwapRouter02} from "@uniswap/swap-router-contracts/contracts/SwapRouter02.sol";
// UniswapV2Factory (=0.5.16) lives in its own linker file, src/v3/V2Artifacts.sol,
// because a =0.7.6 file cannot import a =0.5.16 contract.

contract V3Artifacts {}
