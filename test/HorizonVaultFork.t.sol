// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {HorizonVault} from "../src/HorizonVault.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Mainnet-fork test: proves the vault can call the REAL HSKSwap
///         SwapRouter02 + USDT/WETH pool on HSK Chain mainnet (chain 177).
/// @dev Run with: `forge test --fork-url https://mainnet.hsk.xyz`
///      (or plain `forge test` — the fork is created here from the same URL).
///      Uses `deal` to fund the vault with USDT on the fork; no real funds move.
contract HorizonVaultForkTest is Test {
    // Verified HSK mainnet addresses (see DEPLOY.md).
    address public constant ROUTER = 0x2c16f75b95Cf1390c328aB70e2CEE7f4b80bD8F3;
    address public constant USDT = 0xF1B50eD67A9e2CC94Ad3c477779E2d4cBfFf9029;
    address public constant WETH = 0xefd4bC9afD210517803f293ABABd701CaeeCdfd0;
    address public constant POOL = 0xb92b79ed6b370D5cFee2E14B1D0983C258304C16;

    HorizonVault public vault;
    address public owner = address(this);
    address public agent = address(0xA6E17);

    function setUp() public {
        vm.createSelectFork("https://mainnet.hsk.xyz");
        vault = new HorizonVault(owner, agent, ROUTER);
        vault.setTrackedTokens(USDT, WETH);
        // maxTradeAmount is in tokenIn smallest units; 1000 ether covers
        // both USDT-unit buys and WETH-wei sells.
        vault.setLimits(1000 ether, 500, 1000);
        // Fund the vault with 100 USDT on the fork (deal cheatcode).
        deal(USDT, address(vault), 100e6);
        vault.setInitialFunding(100e6);
    }

    function testForkRealRouterBuy() public {
        // Sanity: the real pool + router have code on the fork.
        assertGt(ROUTER.code.length, 0, "no router code");
        assertGt(POOL.code.length, 0, "no pool code");

        uint256 usdtBefore = IERC20(USDT).balanceOf(address(vault));
        vm.prank(agent);
        uint256 wethOut = vault.trade(USDT, WETH, 3000, 10e6, 0); // sell 10 USDT
        assertGt(wethOut, 0, "zero WETH out");
        assertEq(IERC20(USDT).balanceOf(address(vault)), usdtBefore - 10e6);
        assertEq(IERC20(WETH).balanceOf(address(vault)), wethOut);
        assertGt(vault.entryPrice(), 0, "entry price not set");
        console.log("Fork buy: 10 USDT -> WETH out (wei):", wethOut);
        console.log("Fork buy: entryPrice:", vault.entryPrice());
    }

    function testForkRoundTripBuyThenSell() public {
        vm.prank(agent);
        uint256 wethOut = vault.trade(USDT, WETH, 3000, 10e6, 0);
        vm.prank(agent);
        uint256 usdtOut = vault.trade(WETH, USDT, 3000, wethOut, 0);
        assertGt(usdtOut, 0, "zero USDT back");
        console.log("Fork round trip: 10 USDT -> WETH -> USDT back:", usdtOut);
        console.log("Fork round trip: realizedPnL (USDT units):", vault.realizedPnL());
    }
}
