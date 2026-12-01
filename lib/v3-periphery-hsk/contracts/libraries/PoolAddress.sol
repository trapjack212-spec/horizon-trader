// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity >=0.5.0;

/// @title Provides functions for deriving a pool address from the factory, tokens, and the fee
library PoolAddress {
    // HSK-TESTNET PATCH (2026-12-01): the locally compiled UniswapV3Pool
    // creation-code hash is 0x3f6b... (not the canonical mainnet 0xe34f...),
    // so the pool this factory CREATE2s lives at 0xcdD7... while the
    // canonical libraries compute 0xefa0.... CallbackValidation in the
    // router/quoter therefore reverts on every swap. This patched copy
    // uses the ACTUAL hash so SwapRouter02/QuoterV2 validate callbacks
    // against the real testnet pool. Mainnet (real HSKSwap) is unaffected
    // — it uses the canonical hash.
    bytes32 internal constant POOL_INIT_CODE_HASH = 0x3f6bfd0374cdf1cf9215871b6e3fd167cc673325a8f76eb207630dc7e0962683;

    /// @notice The identifying key of the pool
    struct PoolKey {
        address token0;
        address token1;
        uint24 fee;
    }

    /// @notice Returns PoolKey: the ordered tokens with the matched fee levels
    /// @param tokenA The first token of a pool, unsorted
    /// @param tokenB The second token of a pool, unsorted
    /// @param fee The fee level of the pool
    /// @return Poolkey The pool details with ordered token0 and token1 assignments
    function getPoolKey(
        address tokenA,
        address tokenB,
        uint24 fee
    ) internal pure returns (PoolKey memory) {
        if (tokenA > tokenB) (tokenA, tokenB) = (tokenB, tokenA);
        return PoolKey({token0: tokenA, token1: tokenB, fee: fee});
    }

    /// @notice Deterministically computes the pool address given the factory and PoolKey
    /// @param factory The Uniswap V3 factory contract address
    /// @param key The PoolKey
    /// @return pool The contract address of the V3 pool
    function computeAddress(address factory, PoolKey memory key) internal pure returns (address pool) {
        require(key.token0 < key.token1);
        pool = address(
            uint256(
                keccak256(
                    abi.encodePacked(
                        hex'ff',
                        factory,
                        keccak256(abi.encode(key.token0, key.token1, key.fee)),
                        POOL_INIT_CODE_HASH
                    )
                )
            )
        );
    }
}
