// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {MockERC20} from "../src/MockERC20.sol";
import {HorizonVault} from "../src/HorizonVault.sol";
import {LPSeeder} from "../src/LPSeeder.sol";
import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";

/// @notice Deploys the full Horizon Trader stack on HSK testnet (chain 133):
///         mUSDT + mWETH mocks, canonical Uniswap V3 Factory / SwapRouter02 /
///         QuoterV2 (+ a V2 factory, required by SwapRouter02's constructor),
///         the mUSDT/mWETH pool (fee 3000, seeded at 2000 USDT/WETH),
///         the HorizonVault, and funds it.
/// @dev HSKSwap does NOT exist on testnet, so canonical V3 is deployed here.
///      The V3 contracts are solc 0.7.6, so they are deployed from their
///      compiled artifacts via `vm.deployCode` (see src/v3/V3Artifacts.sol).
///      Liquidity is seeded via LPSeeder (direct pool.mint) instead of
///      NonfungiblePositionManager.
///      Run: PRIVATE_KEY=<burner key> forge script script/DeployTestnet.s.sol \
///           --rpc-url https://testnet.hsk.xyz --broadcast
contract DeployTestnet is Script {
    uint24 public constant FEE = 3000;
    uint256 public constant VAULT_FUNDING = 10_000e6; // 10,000 mUSDT
    // Full-range ticks (multiple of tickSpacing 60 for fee 3000).
    int24 public constant TICK_LOWER = -887220;
    int24 public constant TICK_UPPER = 887220;
    // Liquidity for ~500,000 USDT + ~250 WETH at 2000 USDT/WETH, full range.
    // amount0 ~= L * 2^96 / sqrtP and amount1 ~= L * sqrtP / 2^96, so this L
    // gives ~5e11 token0 units / ~2.5e20 token1 units either way round.
    uint128 public constant SEED_LIQUIDITY = 11180339887000000;

    address internal deployer;
    MockERC20 internal musdt;
    MockERC20 internal mweth;
    address internal factory;
    address internal router;
    address internal pool;

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        deployer = vm.addr(pk);
        vm.startBroadcast(pk);
        _deployMocks();
        _deployV3();
        _createPool();
        _seedLiquidity();
        _deployVault();
        vm.stopBroadcast();
    }

    function _deployMocks() internal {
        musdt = new MockERC20("Mock USDT", "mUSDT", 6);
        mweth = new MockERC20("Mock WETH", "mWETH", 18);
        musdt.mint(deployer, 1_000_000e6);
        mweth.mint(deployer, 1_000 ether);
        console.log("mUSDT:", address(musdt));
        console.log("mWETH:", address(mweth));
    }

    function _deployV3() internal {
        // mWETH stands in for WETH9 (no ETH flows are used).
        factory = vm.deployCode("out/UniswapV3Factory.sol/UniswapV3Factory.json");
        address v2Factory = vm.deployCode(
            "out/UniswapV2Factory.sol/UniswapV2Factory.json", abi.encode(deployer)
        );
        router = vm.deployCode(
            "out/SwapRouter02.sol/SwapRouter02.json",
            // (factoryV2, factoryV3, positionManager, WETH9). positionManager
            // is only used by approveAndCall flows, unused for V3 swaps.
            abi.encode(v2Factory, factory, address(0), address(mweth))
        );
        address quoter = vm.deployCode(
            "out/QuoterV2.sol/QuoterV2.json", abi.encode(factory, address(mweth))
        );
        console.log("UniswapV3Factory:", factory);
        console.log("UniswapV2Factory:", v2Factory);
        console.log("SwapRouter02:", router);
        console.log("QuoterV2:", quoter);
    }

    function _createPool() internal {
        (address token0, address token1, uint256 sqrtPriceX96) = poolConfig(address(musdt), address(mweth));
        pool = IUniswapV3Factory(factory).createPool(token0, token1, FEE);
        IUniswapV3Pool(pool).initialize(uint160(sqrtPriceX96));
        console.log("Pool mUSDT/mWETH (fee 3000):", pool);
        console.log("sqrtPriceX96:", sqrtPriceX96);
    }

    function _seedLiquidity() internal {
        LPSeeder seeder = new LPSeeder(pool, deployer);
        musdt.transfer(address(seeder), 600_000e6);
        mweth.transfer(address(seeder), 300 ether);
        (uint256 amount0, uint256 amount1) = seeder.mintPosition(TICK_LOWER, TICK_UPPER, SEED_LIQUIDITY);
        console.log("LPSeeder:", address(seeder));
        console.log("LP amount0 used:", amount0);
        console.log("LP amount1 used:", amount1);
        seeder.sweep(address(musdt), deployer);
        seeder.sweep(address(mweth), deployer);
    }

    function _deployVault() internal {
        // Vault: owner + agent = deployer (burner) for the testnet demo.
        HorizonVault vault = new HorizonVault(deployer, deployer, router);
        vault.setTrackedTokens(address(musdt), address(mweth));
        // maxTradeAmount is in tokenIn smallest units; 1000 ether covers
        // both USDT-unit buys and WETH-wei sells.
        vault.setLimits(1000 ether, 500, 1000);
        musdt.transfer(address(vault), VAULT_FUNDING);
        vault.setInitialFunding(VAULT_FUNDING);
        console.log("HorizonVault:", address(vault));
        console.log("Vault funded with mUSDT:", VAULT_FUNDING);
        console.log("Deployer (owner+agent):", deployer);
    }

    /// @notice Returns (token0, token1, sqrtPriceX96) for a 2000 USDT/WETH pool.
    function poolConfig(address _usdt, address _weth)
        internal
        pure
        returns (address token0, address token1, uint256 sqrtPriceX96)
    {
        // price = token1 per token0, in RAW token units, as num/den.
        // 1 USDT unit (1e-6 USDT) = 1/2000 WETH = 5e8 wei  -> ratio 5e8/1.
        // 1 WETH wei = 2000e6/1e18 USDT units = 2e-9        -> ratio 2/1e9.
        // (Whole-token ratios like 1/500 are WRONG here: V3 prices are in
        // raw smallest-unit terms, so the 6-vs-18 decimal gap matters.)
        uint256 num;
        uint256 den;
        if (_usdt < _weth) {
            token0 = _usdt;
            token1 = _weth;
            num = 5e8;
            den = 1;
        } else {
            token0 = _weth;
            token1 = _usdt;
            num = 2;
            den = 1_000_000_000;
        }
        sqrtPriceX96 = sqrt((num * (uint256(1) << 192)) / den);
    }

    /// @notice Integer square root (Babylonian method).
    function sqrt(uint256 y) internal pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint256 x = (y / 2) + 1;
            while (x < z) {
                z = x;
                x = (y / x + x) / 2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }
}
