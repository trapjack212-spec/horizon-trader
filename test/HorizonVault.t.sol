// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {HorizonVault} from "../src/HorizonVault.sol";
import {MockERC20} from "../src/MockERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IV3SwapRouter} from "@uniswap/swap-router-contracts/contracts/interfaces/IV3SwapRouter.sol";

/// @notice Minimal mock of the V3 SwapRouter02 exactInputSingle path.
/// @dev Holds token inventory and swaps at a configurable `usdtPerWeth`
///      (USDT smallest units per 1 WETH). Buy: WETH out = USDT in * 1e18 / rate.
///      Sell: USDT out = WETH in * rate / 1e18.
contract MockRouter {
    address public immutable usdt;
    address public immutable weth;
    uint256 public usdtPerWeth; // e.g. 2000e6 = 2000 USDT per WETH

    constructor(address _usdt, address _weth, uint256 _usdtPerWeth) {
        usdt = _usdt;
        weth = _weth;
        usdtPerWeth = _usdtPerWeth;
    }

    function setUsdtPerWeth(uint256 _rate) external {
        usdtPerWeth = _rate;
    }

    function exactInputSingle(IV3SwapRouter.ExactInputSingleParams calldata p)
        external
        returns (uint256 amountOut)
    {
        if (p.tokenIn == usdt) {
            amountOut = (p.amountIn * 1e18) / usdtPerWeth;
        } else {
            amountOut = (p.amountIn * usdtPerWeth) / 1e18;
        }
        require(amountOut >= p.amountOutMinimum, "MockRouter: slippage");
        IERC20(p.tokenIn).transferFrom(msg.sender, address(this), p.amountIn);
        IERC20(p.tokenOut).transfer(p.recipient, amountOut);
    }
}

contract HorizonVaultTest is Test {
    HorizonVault public vault;
    MockERC20 public musdt;
    MockERC20 public mweth;
    MockRouter public router;

    address public owner = address(0xA11CE);
    address public agent = address(0xA6E17);
    address public stranger = address(0xBEEF);

    uint256 public constant INITIAL_USDT = 10_000e6; // 10,000 USDT
    uint256 public constant RATE = 2000e6; // 2000 USDT per WETH

    function setUp() public {
        musdt = new MockERC20("Mock USDT", "mUSDT", 6);
        mweth = new MockERC20("Mock WETH", "mWETH", 18);
        router = new MockRouter(address(musdt), address(mweth), RATE);

        // Router inventory to pay out swaps.
        musdt.mint(address(router), 1_000_000e6);
        mweth.mint(address(router), 1_000 ether);

        vault = new HorizonVault(owner, agent, address(router));

        vm.startPrank(owner);
        vault.setTrackedTokens(address(musdt), address(mweth));
        // maxTradeAmount is denominated in tokenIn smallest units; 1000 ether
        // covers both USDT-unit buys and WETH-wei sells.
        vault.setLimits(1000 ether, 500, 1000);
        vm.stopPrank();

        musdt.mint(address(vault), INITIAL_USDT);
        vm.prank(owner);
        vault.setInitialFunding(INITIAL_USDT);
    }

    function testNonAgentCannotTrade() public {
        vm.prank(stranger);
        vm.expectRevert(HorizonVault.NotAgent.selector);
        vault.trade(address(musdt), address(mweth), 3000, 100e6, 0);
    }

    function testNonOwnerCannotSetLimits() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.setLimits(1, 1, 1);
    }

    function testNonOwnerCannotSetAgent() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.setAgent(stranger);
    }

    function testNonOwnerCannotWithdraw() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.withdraw(address(musdt), 1);
    }

    function testNonOwnerCannotPause() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.pause();
    }

    function testMaxTradeAmountEnforced() public {
        vm.prank(agent);
        vm.expectRevert(HorizonVault.ExceedsMaxTradeAmount.selector);
        vault.trade(address(musdt), address(mweth), 3000, 1001 ether, 0);
    }

    function testPauseBlocksTradeAndUnpauseRestores() public {
        vm.prank(owner);
        vault.pause();
        assertTrue(vault.paused());

        vm.prank(agent);
        vm.expectRevert(HorizonVault.IsPaused.selector);
        vault.trade(address(musdt), address(mweth), 3000, 100e6, 0);

        vm.prank(owner);
        vault.unpause();
        assertFalse(vault.paused());

        vm.prank(agent);
        uint256 out = vault.trade(address(musdt), address(mweth), 3000, 100e6, 0);
        assertGt(out, 0);
    }

    function testBuySetsEntryPriceAndBalances() public {
        vm.prank(agent);
        uint256 out = vault.trade(address(musdt), address(mweth), 3000, 1000e6, 0);
        // 1000 USDT at 2000 USDT/WETH = 0.5 WETH
        assertEq(out, 0.5 ether);
        assertEq(mweth.balanceOf(address(vault)), 0.5 ether);
        assertEq(musdt.balanceOf(address(vault)), INITIAL_USDT - 1000e6);
        assertGt(vault.entryPrice(), 0);
        assertEq(vault.lastTradePrice(), vault.entryPrice());

        (uint256 u, uint256 w, uint256 entry, uint256 last, uint256 funding) = vault.getPosition();
        assertEq(u, INITIAL_USDT - 1000e6);
        assertEq(w, 0.5 ether);
        assertEq(entry, vault.entryPrice());
        assertEq(last, vault.lastTradePrice());
        assertEq(funding, INITIAL_USDT);
    }

    function testSellRealizesProfit() public {
        vm.prank(agent);
        vault.trade(address(musdt), address(mweth), 3000, 1000e6, 0); // buy 0.5 WETH
        router.setUsdtPerWeth(4000e6); // price doubles
        vm.prank(agent);
        uint256 out = vault.trade(address(mweth), address(musdt), 3000, 0.5 ether, 0);
        assertEq(out, 2000e6); // 0.5 WETH * 4000 = 2000 USDT
        assertEq(vault.realizedPnL(), int256(1000e6)); // +1000 USDT profit
    }

    function testDailyLossLimitBlocksRuinousSell() public {
        vm.prank(owner);
        vault.setLimits(1000 ether, 100, 1000); // 1% daily loss limit = 100 USDT
        vm.prank(agent);
        vault.trade(address(musdt), address(mweth), 3000, 1000e6, 0); // buy 0.5 WETH
        router.setUsdtPerWeth(1000e6); // price halves: sell would lose 500 USDT
        vm.prank(agent);
        vm.expectRevert(HorizonVault.DailyLossLimitExceeded.selector);
        vault.trade(address(mweth), address(musdt), 3000, 0.5 ether, 0);
        // Reverted trade changed nothing.
        assertEq(mweth.balanceOf(address(vault)), 0.5 ether);
        assertEq(vault.realizedPnL(), 0);
    }

    function testOwnerWithdraw() public {
        vm.prank(owner);
        vault.withdraw(address(musdt), 500e6);
        assertEq(musdt.balanceOf(owner), 500e6);
        assertEq(musdt.balanceOf(address(vault)), INITIAL_USDT - 500e6);
    }

    function testSetAgent() public {
        address newAgent = address(0xB07);
        vm.prank(owner);
        vault.setAgent(newAgent);
        assertEq(vault.agent(), newAgent);
        // Old agent can no longer trade.
        vm.prank(agent);
        vm.expectRevert(HorizonVault.NotAgent.selector);
        vault.trade(address(musdt), address(mweth), 3000, 100e6, 0);
    }
}
