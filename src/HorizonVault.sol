// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IV3SwapRouter} from "@uniswap/swap-router-contracts/contracts/interfaces/IV3SwapRouter.sol";

/// @title HorizonVault
/// @notice Least-privilege trading vault for the Horizon Trader hackathon entry.
/// @dev Holds funds. Only the designated off-chain `agent` may call `trade()`.
///      Only the `owner` may change the agent, limits, pause state, or withdraw.
///      Trades route through a Uniswap V3 SwapRouter02 (HSKSwap on HSK Chain).
///      Price convention: lastTradePrice = amountOut * 1e18 / amountIn
///      (amountOut per 1 amountIn, 18-decimal fixed point).
///      entryPrice uses the same convention for a USDT -> WETH buy, so the
///      USDT cost basis of WETH sold later is amountIn * 1e18 / entryPrice.
contract HorizonVault is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice The off-chain trading agent allowed to call trade().
    address public agent;
    /// @notice Uniswap V3 SwapRouter02 (HSKSwap router on HSK Chain).
    /// @dev SwapRouter02's ExactInputSingleParams has NO deadline field
    ///      (unlike the older v3-periphery SwapRouter) — deadline enforcement
    ///      lives in its multicall. Calling it with the old 8-field struct
    ///      hits a nonexistent selector and reverts.
    IV3SwapRouter public immutable router;

    /// @notice Max amountIn (in tokenIn smallest units) for a single trade.
    uint256 public maxTradeAmount;
    /// @notice Max cumulative realized loss, in bps of initialFunding, before trades halt.
    uint256 public dailyLossLimitBps;
    /// @notice Stop-loss threshold in bps vs entryPrice (enforced off-chain by the agent; stored on-chain as the agreed policy).
    uint256 public stopLossBps;

    /// @notice True while trading is paused.
    bool public paused;

    /// @notice Price (amountOut * 1e18 / amountIn) of the most recent trade.
    uint256 public lastTradePrice;
    /// @notice Price of the most recent USDT -> WETH buy (cost basis reference).
    uint256 public entryPrice;
    /// @notice Cumulative realized P&L in USDT smallest units (can be negative).
    int256 public realizedPnL;
    /// @notice Funding baseline (USDT smallest units) set by the owner after funding; basis for the daily-loss limit.
    uint256 public initialFunding;

    /// @notice USDT token tracked as the quote asset (set by owner; zero = untracked).
    address public usdt;
    /// @notice WETH token tracked as the base asset (set by owner; zero = untracked).
    address public weth;

    event TradeExecuted(address indexed tokenIn, address indexed tokenOut, uint256 amountIn, uint256 amountOut, uint256 price);
    event LimitsUpdated(uint256 maxTradeAmount, uint256 dailyLossLimitBps, uint256 stopLossBps);
    event AgentUpdated(address indexed oldAgent, address indexed newAgent);
    event Paused(address indexed by);
    event Unpaused(address indexed by);
    event TrackedTokensUpdated(address indexed usdt, address indexed weth);
    event InitialFundingSet(uint256 amount);

    error NotAgent();
    error IsPaused();
    error ZeroAmount();
    error ExceedsMaxTradeAmount();
    error DailyLossLimitExceeded();
    error ZeroAddress();

    modifier onlyAgent() {
        if (msg.sender != agent) revert NotAgent();
        _;
    }

    modifier whenNotPaused() {
        if (paused) revert IsPaused();
        _;
    }

    constructor(address _owner, address _agent, address _router) Ownable(_owner) {
        if (_owner == address(0) || _agent == address(0) || _router == address(0)) revert ZeroAddress();
        agent = _agent;
        router = IV3SwapRouter(_router);
        // Conservative defaults; owner tightens via setLimits().
        maxTradeAmount = 1000 * 1e6; // 1,000 USDT (6 decimals)
        dailyLossLimitBps = 500; // 5%
        stopLossBps = 1000; // 10%
    }

    /// @notice Execute one swap via the V3 router. Agent-only, blocked when paused.
    /// @param tokenIn Token sold. @param tokenOut Token bought.
    /// @param fee Pool fee tier (e.g. 3000 = 0.30%).
    /// @param amountIn Amount of tokenIn to sell (must be <= maxTradeAmount).
    /// @param amountOutMinimum Slippage protection; reverts below this.
    /// @return amountOut Amount of tokenOut received.
    function trade(
        address tokenIn,
        address tokenOut,
        uint24 fee,
        uint256 amountIn,
        uint256 amountOutMinimum
    ) external onlyAgent whenNotPaused nonReentrant returns (uint256 amountOut) {
        if (amountIn == 0) revert ZeroAmount();
        if (amountIn > maxTradeAmount) revert ExceedsMaxTradeAmount();

        IERC20(tokenIn).forceApprove(address(router), amountIn);

        IV3SwapRouter.ExactInputSingleParams memory params = IV3SwapRouter.ExactInputSingleParams({
            tokenIn: tokenIn,
            tokenOut: tokenOut,
            fee: fee,
            recipient: address(this),
            amountIn: amountIn,
            amountOutMinimum: amountOutMinimum,
            sqrtPriceLimitX96: 0
        });
        amountOut = router.exactInputSingle(params);

        uint256 price = (amountOut * 1e18) / amountIn;
        lastTradePrice = price;

        bool isBuy = (usdt != address(0) && weth != address(0))
            ? (tokenIn == usdt && tokenOut == weth)
            : false;
        bool isSell = (usdt != address(0) && weth != address(0))
            ? (tokenIn == weth && tokenOut == usdt)
            : false;

        if (isBuy) {
            entryPrice = price;
        } else if (isSell && entryPrice > 0) {
            // USDT cost basis of the WETH sold, in USDT smallest units.
            uint256 costBasis = (amountIn * 1e18) / entryPrice;
            realizedPnL += int256(amountOut) - int256(costBasis);
            if (initialFunding > 0 && dailyLossLimitBps > 0 && realizedPnL < 0) {
                uint256 loss = uint256(-realizedPnL);
                if (loss * 10_000 > dailyLossLimitBps * initialFunding) {
                    revert DailyLossLimitExceeded();
                }
            }
        }

        emit TradeExecuted(tokenIn, tokenOut, amountIn, amountOut, price);
    }

    /// @notice Replace the trading agent. Owner-only.
    function setAgent(address _agent) external onlyOwner {
        if (_agent == address(0)) revert ZeroAddress();
        address oldAgent = agent;
        agent = _agent;
        emit AgentUpdated(oldAgent, _agent);
    }

    /// @notice Update trading limits. Owner-only.
    function setLimits(uint256 _maxTradeAmount, uint256 _dailyLossLimitBps, uint256 _stopLossBps) external onlyOwner {
        maxTradeAmount = _maxTradeAmount;
        dailyLossLimitBps = _dailyLossLimitBps;
        stopLossBps = _stopLossBps;
        emit LimitsUpdated(_maxTradeAmount, _dailyLossLimitBps, _stopLossBps);
    }

    /// @notice Pause trading (withdrawals still possible). Owner-only.
    function pause() external onlyOwner {
        paused = true;
        emit Paused(msg.sender);
    }

    /// @notice Resume trading. Owner-only.
    function unpause() external onlyOwner {
        paused = false;
        emit Unpaused(msg.sender);
    }

    /// @notice Withdraw tokens to the owner. Owner-only.
    function withdraw(address token, uint256 amount) external onlyOwner nonReentrant {
        IERC20(token).safeTransfer(owner(), amount);
    }

    /// @notice Set the USDT/WETH pair the vault tracks for entry price + realized P&L. Owner-only.
    function setTrackedTokens(address _usdt, address _weth) external onlyOwner {
        usdt = _usdt;
        weth = _weth;
        emit TrackedTokensUpdated(_usdt, _weth);
    }

    /// @notice Set the funding baseline used by the daily-loss limit. Owner-only.
    function setInitialFunding(uint256 _amount) external onlyOwner {
        initialFunding = _amount;
        emit InitialFundingSet(_amount);
    }

    /// @notice Vault position snapshot.
    /// @return usdtBalance USDT balance (0 if tracked tokens unset).
    /// @return wethBalance WETH balance (0 if tracked tokens unset).
    /// @return _entryPrice Price of the last USDT -> WETH buy.
    /// @return _lastTradePrice Price of the most recent trade.
    /// @return _initialFunding Funding baseline set by the owner.
    function getPosition()
        external
        view
        returns (
            uint256 usdtBalance,
            uint256 wethBalance,
            uint256 _entryPrice,
            uint256 _lastTradePrice,
            uint256 _initialFunding
        )
    {
        usdtBalance = usdt == address(0) ? 0 : IERC20(usdt).balanceOf(address(this));
        wethBalance = weth == address(0) ? 0 : IERC20(weth).balanceOf(address(this));
        _entryPrice = entryPrice;
        _lastTradePrice = lastTradePrice;
        _initialFunding = initialFunding;
    }
}
