// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {HorizonVault} from "../src/HorizonVault.sol";

/// @notice Deploys a PATCHED SwapRouter02 + QuoterV2 + fresh HorizonVault on
///         HSK testnet (chain 133), reusing the existing factory / pool / LP
///         from the 2026-12-01 deployment.
/// @dev WHY: the locally compiled UniswapV3Pool creation-code hash is
///      0x3f6b... (not the canonical mainnet 0xe34f...), so the pool lives
///      at 0xcdD7... while the canonical v3-periphery PoolAddress library
///      computes 0xefa0.... CallbackValidation in the canonical router /
///      quoter therefore reverts on every swap (empty revert, verified by
///      static eth_call of vault.trade()). This script MUST be run with the
///      hsk-testnet profile, whose remapping points the v3-periphery imports
///      at lib/v3-periphery-hsk (one-line hash patch). The vault is NOT
///      funded here — withdraw the 10,000 mUSDT from the old vault and
///      transfer it to the new one afterwards (owner = deployer).
///      Run: PRIVATE_KEY=<burner key> FOUNDRY_PROFILE=hsk-testnet \
///           forge script script/DeployPatchedRouter.s.sol \
///           --rpc-url https://testnet.hsk.xyz --broadcast
contract DeployPatchedRouter is Script {
    address public constant FACTORY_V3 = 0x104647A78D29730C4C91f09ABBcBE3d1aCcfcD14;
    address public constant FACTORY_V2 = 0x1A535A924cb75a7B842d1Fd372Fd9058b48185E5;
    address public constant MUSDT = 0xF82B3373fA042dE5896D162db3D944a36FC948E8;
    address public constant MWETH = 0x564F7F0f0288086Ac04dA37eB1dEdCE0f86D1194;
    address public constant OLD_VAULT = 0x68784833b966d92f90Dd63750D069e4C9b8763e9;
    uint256 public constant VAULT_FUNDING = 10_000e6; // 10,000 mUSDT

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);
        vm.startBroadcast(pk);

        address router = vm.deployCode(
            "out/SwapRouter02.sol/SwapRouter02.json",
            abi.encode(FACTORY_V2, FACTORY_V3, address(0), MWETH)
        );
        address quoter = vm.deployCode(
            "out/QuoterV2.sol/QuoterV2.json", abi.encode(FACTORY_V3, MWETH)
        );
        console.log("Patched SwapRouter02:", router);
        console.log("Patched QuoterV2:", quoter);

        HorizonVault vault = new HorizonVault(deployer, deployer, router);
        vault.setTrackedTokens(MUSDT, MWETH);
        vault.setLimits(1000 ether, 500, 1000);
        vault.setInitialFunding(VAULT_FUNDING);
        console.log("New HorizonVault:", address(vault));
        console.log("Old vault (funds to move):", OLD_VAULT);
        console.log("Deployer (owner+agent):", deployer);
        vm.stopBroadcast();
    }
}
