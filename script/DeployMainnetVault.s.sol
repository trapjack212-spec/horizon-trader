// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {HorizonVault} from "../src/HorizonVault.sol";

/// @notice Deploys ONLY the HorizonVault against the REAL HSKSwap router on
///         HSK mainnet (chain 177). No testnet infra, no funding — the user
///         funds the vault afterwards. MAINNET USE ONLY WITH REAL FUNDS.
/// @dev Run: PRIVATE_KEY=<key> OWNER=<addr> AGENT=<addr> \
///           forge script script/DeployMainnetVault.s.sol \
///           --rpc-url https://mainnet.hsk.xyz --broadcast
contract DeployMainnetVault is Script {
    // Verified HSK mainnet addresses.
    address public constant HSK_SWAP_ROUTER = 0x2c16f75b95Cf1390c328aB70e2CEE7f4b80bD8F3;
    address public constant USDT = 0xF1B50eD67A9e2CC94Ad3c477779E2d4cBfFf9029;
    address public constant WETH = 0xefd4bC9afD210517803f293ABABd701CaeeCdfd0;

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address owner = vm.envAddress("OWNER");
        address agent = vm.envAddress("AGENT");
        vm.startBroadcast(pk);

        HorizonVault vault = new HorizonVault(owner, agent, HSK_SWAP_ROUTER);
        vault.setTrackedTokens(USDT, WETH);
        vault.setLimits(1000 ether, 500, 1000);
        console.log("HorizonVault (mainnet):", address(vault));
        console.log("Owner:", owner);
        console.log("Agent:", agent);
        console.log("Router (HSKSwap):", HSK_SWAP_ROUTER);

        vm.stopBroadcast();
    }
}
