// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title MockERC20
/// @notice Mintable ERC20 with configurable decimals. TESTNET ONLY — used to
///         stand in for USDT (6 decimals) and WETH (18 decimals) on HSK testnet,
///         where HSKSwap does not exist and no real USDT/WETH are deployed.
contract MockERC20 is ERC20, Ownable {
    uint8 private immutable _decimals;

    constructor(string memory name_, string memory symbol_, uint8 decimals_)
        ERC20(name_, symbol_)
        Ownable(msg.sender)
    {
        _decimals = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }

    /// @notice Mint tokens. Owner (deployer) only.
    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }
}
