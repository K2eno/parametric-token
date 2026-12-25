// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";

import "../../src/agentic/Router.sol";
import "../../src/agentic/Core.sol";
import "../../src/agentic/Permissions.sol";
import "../../src/agentic/Agentic.sol";
import "../../src/agentic/AgenticEngine.sol";
import "../../src/interfaces/IAgenticToken.sol";
import "../../src/mock/AssetToken.sol";

/**
 * @title AgenticQuoteOrderRegressionTest
 * @notice Regression vectors for wallet redemption quotes on merged Agentic balances (Issue #1).
 *
 * Fixture (Commercial sector = 0, 3% redemption fee, upperSpeedLimit = 10, upperQualityLimit = 1000):
 *  - source:      100 tokens at (speed = 4, quality = 800)  [weight = 400,500]
 *  - destination: 100 tokens at (speed = 8, quality = 600)  [weight = 540,900]
 *
 * Because sequential merges apply integer floor division on speed and quality, routes starting
 * with the exact same first transfer (`50`) can yield both the best and worst payouts across
 * permutations, and greedy hop-by-hop loss minimization misses the end-to-end optimum.
 * Wallets should simulate full-route redemption quotes (or route into an empty sub-account).
 */
contract AgenticQuoteOrderRegressionTest is Test {
    Core public core;
    Permissions public permissions;
    Agentic public tokenLogic;

    address public feeCollector = address(0x2);
    address public source = address(0x10);
    address public destination = address(0x20);

    uint64 public constant UPPER_SPEED_LIMIT = 10;
    uint64 public constant UPPER_QUALITY_LIMIT = 1000;
    uint64 public constant COMMERCIAL = 0;

    function setUp() public {
        core = new Core();
        permissions = new Permissions();
        tokenLogic = new Agentic();
    }

    function _setupFixture()
        internal
        returns (IAgenticToken tok, AgenticEngine eng, AssetToken usdt)
    {
        usdt = new AssetToken("USDT", "USDT", 1_000_000);
        Router router = new Router(
            address(core),
            address(permissions),
            address(tokenLogic),
            "AgenticToken",
            "AGNT"
        );
        eng = new AgenticEngine(address(router), address(usdt), feeCollector);
        tok = IAgenticToken(address(router));
        tok.setEngine(address(eng));
        eng.setUpperParamLimits(UPPER_SPEED_LIMIT, UPPER_QUALITY_LIMIT);

        _mintInitial(eng, usdt, source, 100e18, 4, 800);
        _mintInitial(eng, usdt, destination, 100e18, 8, 600);
    }

    function _mintInitial(
        AgenticEngine eng,
        AssetToken usdt,
        address holder,
        uint256 amount,
        uint64 speedVal,
        uint64 qualityVal
    ) internal {
        vm.startPrank(holder);
        usdt.mint(10_000e18);
        usdt.approve(address(eng), type(uint256).max);
        eng.mint(holder, amount, COMMERCIAL, speedVal, qualityVal);
        vm.stopPrank();
    }

    function _runThreeHopRouteAndRedeem(
        uint256 a,
        uint256 b,
        uint256 c
    ) internal returns (uint256 netUsdt) {
        (
            IAgenticToken tok,
            AgenticEngine eng,
            AssetToken usdt
        ) = _setupFixture();

        vm.startPrank(source);
        tok.transfer(destination, a);
        tok.transfer(destination, b);
        tok.transfer(destination, c);
        vm.stopPrank();

        uint256 usdtBefore = usdt.balanceOf(destination);
        vm.prank(destination);
        eng.redeem(0, 200e18);
        netUsdt = usdt.balanceOf(destination) - usdtBefore;
    }

    function test_SameFirstTransfer_ChangesRedemptionQuote() public {
        // Same first transfer (50 tokens) yields two extreme payouts across permutations
        uint256 route50_20_30 = _runThreeHopRouteAndRedeem(50e18, 20e18, 30e18);
        uint256 route50_30_20 = _runThreeHopRouteAndRedeem(50e18, 30e18, 20e18);
        uint256 route30_20_50 = _runThreeHopRouteAndRedeem(30e18, 20e18, 50e18);

        assertEq(route50_20_30, 9_118_000_000_000_000_000_000); // 9,118.00 USDT
        assertEq(route50_30_20, 9_108_300_000_000_000_000_000); // 9,108.30 USDT
        assertEq(route30_20_50, 9_114_120_000_000_000_000_000); // 9,114.12 USDT
        assertGt(route50_20_30, route50_30_20);
    }

    function test_OptimalSplitVsEmptySubAccount_Baseline() public {
        // Minimum merge loss lower bound (400 whole-token weight units) reached by 10 -> 60 -> 30
        uint256 route10_60_30 = _runThreeHopRouteAndRedeem(10e18, 60e18, 30e18);
        assertEq(route10_60_30, 9_127_700_000_000_000_000_000); // 9,127.70 USDT

        // Routing into an empty sub-account avoids merging and eliminates all rounding loss
        (
            IAgenticToken tok,
            AgenticEngine eng,
            AssetToken usdt
        ) = _setupFixture();

        vm.startPrank(destination);
        tok.convertToSuper();
        assertEq(tok.createSubAccount(), 1);
        vm.stopPrank();

        vm.prank(source);
        tok.parametricTransfer(0, destination, 1, 100e18);

        uint256 usdtBefore = usdt.balanceOf(destination);
        vm.startPrank(destination);
        eng.redeem(0, 100e18);
        eng.redeem(1, 100e18);
        vm.stopPrank();
        uint256 unmergedNet = usdt.balanceOf(destination) - usdtBefore;

        assertEq(unmergedNet, 9_131_580_000_000_000_000_000); // 9,131.58 USDT (0 rounding loss)
        assertGt(unmergedNet, route10_60_30);
    }
}
