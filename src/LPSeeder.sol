// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {IUniswapV3MintCallback} from "@uniswap/v3-core/contracts/interfaces/callback/IUniswapV3MintCallback.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title LPSeeder
/// @notice Seeds liquidity in a V3 pool by calling `pool.mint` directly and
///         paying the callback from its own balances. Used on HSK testnet
///         instead of NonfungiblePositionManager (which would drag in the
///         NFTDescriptor/base64 dependency tree). TESTNET ONLY helper.
/// @dev Fund this contract with token0/token1 first, then call mintPosition.
///      Leftovers can be swept back to the owner.
contract LPSeeder is IUniswapV3MintCallback {
    address public immutable pool;
    address public immutable token0;
    address public immutable token1;
    address public immutable owner;

    constructor(address _pool, address _owner) {
        pool = _pool;
        token0 = IUniswapV3Pool(_pool).token0();
        token1 = IUniswapV3Pool(_pool).token1();
        owner = _owner;
    }

    function uniswapV3MintCallback(uint256 amount0Owed, uint256 amount1Owed, bytes calldata) external override {
        require(msg.sender == pool, "LPSeeder: not pool");
        if (amount0Owed > 0) IERC20(token0).transfer(msg.sender, amount0Owed);
        if (amount1Owed > 0) IERC20(token1).transfer(msg.sender, amount1Owed);
    }

    /// @notice Mint a position owned by this contract.
    function mintPosition(int24 tickLower, int24 tickUpper, uint128 liquidity)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        require(msg.sender == owner, "LPSeeder: not owner");
        return IUniswapV3Pool(pool).mint(address(this), tickLower, tickUpper, liquidity, "");
    }

    /// @notice Return leftover tokens to the owner.
    function sweep(address token, address to) external {
        require(msg.sender == owner, "LPSeeder: not owner");
        IERC20(token).transfer(to, IERC20(token).balanceOf(address(this)));
    }
}
