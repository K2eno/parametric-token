// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";

import "../../src/agentic/Router.sol";
import "../../src/agentic/Core.sol";
import "../../src/agentic/Permissions.sol";
import "../../src/agentic/Agentic.sol";
import "../../src/agentic/AgenticEngine.sol";
import "../../src/interfaces/IAgenticToken.sol";
import "../../src/interfaces/spec/IERC8378Permissions.sol";
import "../../src/mock/AssetToken.sol";

/**
 * @title TrustyPodMigrationTest
 * @notice Trusty Wallet Pod-to-Pod recovery / migration example for ERC-8378 (Agentic token).
 *
 * Demonstrates across two Super accounts (`oldPod` -> `newPod`) with subIds 0 and 1:
 *  1. What follows assets on transfer: balances and (sector, speed, quality) parameters.
 *  2. Safe 3-step inbound permission migration (`pin exact current values -> transfer -> restore intervals`)
 *     so existing holdings outside a tightened permission range can migrate without front-running risk.
 *  3. What stays on `oldPod` and requires fresh authorization on `newPod`:
 *     - Super-account topology (`convertToSuper` + `createSubAccount`)
 *     - Spender allowances (`approve` / `approveForSub`, including `oneOff` / `committedUntil`)
 *     - Engine origination whitelist (`AgenticEngine.whitelist` for Nonprofit minting, while redeeming works immediately)
 */
contract TrustyPodMigrationTest is Test {
    Router public router;
    Core public core;
    Permissions public permissions;
    Agentic public tokenLogic;
    AgenticEngine public engine;
    AssetToken public usdt;

    address public admin = address(0x1);
    address public feeCollector = address(0x2);
    address public oldPod = address(0x10);
    address public newPod = address(0x20);
    address public agent = address(0x30);
    address public oldAgent = address(0x31);
    address public stranger = address(0x40);

    uint64 public constant UPPER_SPEED_LIMIT = 10;
    uint64 public constant UPPER_QUALITY_LIMIT = 1000;
    uint64 public constant COMMERCIAL = 0;
    uint64 public constant NONPROFIT = 1;

    uint8 public constant IDX_SECTOR = 0;
    uint8 public constant IDX_SPEED = 1;
    uint8 public constant IDX_QUALITY = 2;

    function setUp() public {
        vm.warp(1_700_000_000);

        usdt = new AssetToken("USDT", "USDT", 1_000_000);

        core = new Core();
        permissions = new Permissions();
        tokenLogic = new Agentic();

        router = new Router(
            address(core),
            address(permissions),
            address(tokenLogic),
            "AgenticToken",
            "AGNT"
        );

        engine = new AgenticEngine(
            address(router),
            address(usdt),
            feeCollector
        );

        _token().setEngine(address(engine));
        engine.setUpperParamLimits(UPPER_SPEED_LIMIT, UPPER_QUALITY_LIMIT);
        engine.updateWhitelist(oldPod, true);

        router.transferOwnership(admin);
        engine.transferOwnership(admin);

        _fundUsdt(oldPod, 100_000e18);
        _fundUsdt(newPod, 100_000e18);
        _fundUsdt(stranger, 100_000e18);
    }

    function _token() internal view returns (IAgenticToken) {
        return IAgenticToken(address(router));
    }

    function _fundUsdt(address account, uint256 amount) internal {
        vm.startPrank(account);
        usdt.mint(amount);
        usdt.approve(address(engine), type(uint256).max);
        vm.stopPrank();
    }

    function _pinSubPermissions(
        IAgenticToken tok,
        address fromPod,
        address toPod,
        uint48 subId
    ) internal {
        uint64 spd = tok.speed(fromPod, subId);
        uint64 qty = tok.quality(fromPod, subId);
        vm.startPrank(toPod);
        tok.permitForSub(subId, IDX_SPEED, true, spd, spd, false);
        tok.permitForSub(subId, IDX_QUALITY, true, qty, qty, false);
        vm.stopPrank();
    }

    function _copySubPermissions(
        IAgenticToken tok,
        address fromPod,
        address toPod,
        uint48 subId
    ) internal {
        IERC8378Permissions.IndexedPermission[] memory perms = tok
            .allPermissionsOf(fromPod, subId);
        vm.startPrank(toPod);
        for (uint256 i = 0; i < perms.length; i++) {
            tok.permitForSub(
                subId,
                perms[i].paramIndex,
                true,
                perms[i].min,
                perms[i].max,
                perms[i].soft
            );
        }
        vm.stopPrank();
    }

    function _countKnownActiveSpenders(
        IAgenticToken tok,
        address owner,
        address[] memory knownSpenders
    ) internal view returns (uint64 count) {
        for (uint256 i = 0; i < knownSpenders.length; i++) {
            if (tok.allowance(owner, knownSpenders[i]) > 0) count++;
        }
    }

    function test_FullPodMigration_BalancesParametersPermissionsAndFreshAuth()
        public
    {
        IAgenticToken tok = _token();
        uint64 commitmentDeadline = uint64(block.timestamp + 1 days);

        // =========================================================================
        // 1. Setup oldPod (pre-quantum Pod) with isolated subId = 0 and subId = 1
        // =========================================================================
        vm.startPrank(oldPod);

        // Mint Nonprofit tokens first, convert to Super (creates subId = 0),
        // create subId = 1, move Nonprofit to subId = 1, then mint Commercial into subId = 0.
        engine.mint(oldPod, 50e18, NONPROFIT, 4, 9);
        tok.convertToSuper();
        uint48 createdSub = tok.createSubAccount();
        assertEq(createdSub, 1);

        tok.parametricTransfer(0, oldPod, 1, 50e18);
        engine.mint(oldPod, 100e18, COMMERCIAL, 5, 8);

        // oldPod holds speed = 5 in subId = 0, then later tightens inbound speed rule to [8, 10].
        // Existing balance (speed = 5) remains valid on oldPod.
        tok.permitForSub(0, IDX_SPEED, true, 8, 10, true);
        tok.permitForSub(0, IDX_QUALITY, true, 7, 10, false);

        tok.permitForSub(1, IDX_SPEED, true, 3, 10, false);
        tok.permitForSub(1, IDX_QUALITY, true, 8, 10, false);

        // Forgotten legacy approval (`oldAgent`) plus active sub-account delegation (`agent`).
        tok.approve(oldAgent, 20e18);
        assertEq(tok.nonZeroSpenderCount(oldPod), 1);
        tok.approve(oldAgent, 25e18); // updating non-zero allowance keeps count at 1
        assertEq(tok.nonZeroSpenderCount(oldPod), 1);

        tok.approve(agent, 50e18);
        tok.approveForSub(1, agent, 30e18, false, commitmentDeadline);
        assertEq(tok.nonZeroSpenderCount(oldPod), 2);
        vm.stopPrank();

        // =========================================================================
        // 2. Initialize newPod (post-quantum Pod) structure
        // =========================================================================
        assertFalse(tok.isSuperAccount(newPod));
        vm.startPrank(newPod);
        tok.convertToSuper(); // subId = 0
        assertEq(tok.createSubAccount(), 1); // subId = 1
        vm.stopPrank();

        // Pitfall check: copying oldPod's tightened [8, 10] rule BEFORE transfer bricks migration
        // because oldPod's subId = 0 tokens have speed = 5 (< 8) and from (oldPod) != to (newPod).
        vm.prank(newPod);
        tok.permitForSub(0, IDX_SPEED, true, 8, 10, true);

        vm.prank(oldPod);
        vm.expectRevert("Permission violation");
        tok.parametricTransfer(0, newPod, 0, 100e18);

        // =========================================================================
        // 3. Safe 3-step migration: (A) Pin exact values -> (B) Transfer -> (C) Restore policy
        // =========================================================================

        // (A) Pre-transfer pin on newPod matching oldPod's exact mutable parameters (soft = false).
        // This lets speed = 5 pass while blocking third-party dust with mismatched parameters.
        _pinSubPermissions(tok, oldPod, newPod, 0);
        _pinSubPermissions(tok, oldPod, newPod, 1);

        // Stranger trying to poison newPod subId = 0 with speed = 7 is blocked before transfer.
        vm.prank(stranger);
        engine.mint(stranger, 1e18, COMMERCIAL, 7, 8);
        vm.prank(stranger);
        vm.expectRevert("Permission violation");
        tok.parametricTransfer(0, newPod, 0, 1e18);

        // (B) Transfer balances & parameters from oldPod -> newPod.
        // Active `committedUntil` allowance on oldPod does NOT trap owner recovery transfers.
        vm.startPrank(oldPod);
        tok.parametricTransfer(0, newPod, 0, 100e18);
        tok.parametricTransfer(1, newPod, 1, 50e18);
        vm.stopPrank();

        // Balances & parameters moved cleanly to newPod; oldPod is emptied and reset to 0.
        assertEq(tok.parametricBalanceOf(newPod, 0), 100e18);
        assertEq(tok.sector(newPod, 0), COMMERCIAL);
        assertEq(tok.speed(newPod, 0), 5);
        assertEq(tok.quality(newPod, 0), 8);

        assertEq(tok.parametricBalanceOf(newPod, 1), 50e18);
        assertEq(tok.sector(newPod, 1), NONPROFIT);
        assertEq(tok.speed(newPod, 1), 4);
        assertEq(tok.quality(newPod, 1), 9);

        assertEq(tok.balanceOf(oldPod), 0);
        assertEq(tok.speed(oldPod, 0), 0);
        assertEq(tok.quality(oldPod, 1), 0);

        // (C) Mirror oldPod's real inbound permissions onto newPod (wallet/migration layer).
        _copySubPermissions(tok, oldPod, newPod, 0);
        _copySubPermissions(tok, oldPod, newPod, 1);

        IERC8378Permissions.Permission memory restored = tok.permissionOf(
            newPod,
            0,
            IDX_SPEED
        );
        assertTrue(restored.enabled);
        assertEq(restored.min, 8);
        assertEq(restored.max, 10);
        assertTrue(restored.soft);

        // =========================================================================
        // 4. What stayed on oldPod & what requires fresh authorization on newPod
        // =========================================================================

        // (A) Agent allowance stayed on oldPod; agent has ZERO authority on newPod.
        // Despite zero balance on oldPod, nonZeroSpenderCount still reports both spenders (2),
        // while newPod starts at 0. Comparing against known spenders reveals 1 unidentified spender.
        assertEq(tok.nonZeroSpenderCount(oldPod), 2);
        assertEq(tok.nonZeroSpenderCount(newPod), 0);
        {
            address[] memory known = new address[](1);
            known[0] = agent;
            uint64 knownActive = _countKnownActiveSpenders(tok, oldPod, known);
            uint64 unidentified = tok.nonZeroSpenderCount(oldPod) - knownActive;
            assertEq(knownActive, 1);
            assertEq(unidentified, 1);
        }

        (uint48 oldSubId, uint256 oldSubAmount, , uint64 oldCommitted) = tok
            .subAllowance(oldPod, agent);
        assertEq(oldSubId, 1);
        assertEq(oldSubAmount, 30e18);
        assertEq(oldCommitted, commitmentDeadline);
        assertEq(tok.allowance(newPod, agent), 0);

        vm.prank(agent);
        vm.expectRevert("Insufficient allowance");
        tok.parametricTransferFrom(newPod, 1, agent, 0, 10e18);

        // newPod explicitly grants fresh sub-account authorization (one-off) to `agent`.
        vm.startPrank(newPod);
        tok.approve(agent, 25e18);
        tok.approveForSub(1, agent, 25e18, true, 0);
        assertEq(tok.nonZeroSpenderCount(newPod), 1);
        vm.stopPrank();

        vm.prank(agent);
        tok.parametricTransferFrom(newPod, 1, agent, 0, 10e18);
        assertEq(tok.parametricBalanceOf(agent, 0), 10e18);
        assertEq(tok.parametricBalanceOf(newPod, 1), 40e18);
        assertEq(tok.allowance(newPod, agent), 0); // 25e18 oneOff consumed entire total
        assertEq(tok.nonZeroSpenderCount(newPod), 0);

        // (B) Engine whitelist stayed on oldPod:
        // newPod can redeem migrated Nonprofit tokens immediately at the 1% Nonprofit fee,
        // but CANNOT mint new Nonprofit tokens without fresh whitelist approval.
        assertTrue(engine.whitelist(oldPod));
        assertFalse(engine.whitelist(newPod));

        uint256 feeBefore = usdt.balanceOf(feeCollector);
        vm.prank(newPod);
        engine.redeem(1, 10e18);
        uint256 gross =
            (uint256(engine.BASE_PRICE()) * (4 + 1) * (9 + 1) * 10e18) / 1e8;
        assertEq(
            usdt.balanceOf(feeCollector) - feeBefore,
            (gross * engine.NONPROFIT_FEE()) / 1e8
        );

        vm.prank(newPod);
        vm.expectRevert("Not whitelisted");
        engine.mint(newPod, 10e18, NONPROFIT, 4, 9);

        vm.prank(admin);
        engine.updateWhitelist(newPod, true);

        // Fresh whitelist authorization works: newPod can now mint Nonprofit tokens
        vm.prank(newPod);
        engine.mint(agent, 10e18, NONPROFIT, 4, 9);
        assertEq(tok.parametricBalanceOf(agent, 0), 20e18);

        // =========================================================================
        // 5. Post-migration re-funding & revocation checks on oldPod
        // =========================================================================

        // Re-fund oldPod subId = 1 without issuing any new approvals (e.g., stray transfer back).
        // Because agent's old allowance survived on oldPod, empty balance alone did not revoke authority.
        vm.prank(newPod);
        tok.parametricTransfer(1, oldPod, 1, 15e18);

        vm.prank(agent);
        tok.parametricTransferFrom(oldPod, 1, agent, 0, 10e18);
        assertEq(tok.parametricBalanceOf(oldPod, 1), 5e18);
        assertEq(tok.parametricBalanceOf(agent, 0), 30e18);
        assertEq(tok.nonZeroSpenderCount(oldPod), 2); // partial spend keeps count unchanged

        // Revocation is blocked while committedUntil is still active.
        vm.prank(oldPod);
        vm.expectRevert("Committed allowance can't be reduced");
        tok.approve(agent, 0);

        // Once commitment expires and revocation is permitted, approve(0) ends agent's authority
        // even if oldPod holds remaining balance or is re-funded again.
        vm.warp(commitmentDeadline + 1);
        vm.prank(oldPod);
        tok.approve(agent, 0);
        assertEq(tok.allowance(oldPod, agent), 0);
        assertEq(tok.nonZeroSpenderCount(oldPod), 1); // forgotten oldAgent still remains

        vm.prank(newPod);
        tok.parametricTransfer(1, oldPod, 1, 5e18);

        vm.prank(agent);
        vm.expectRevert("Insufficient allowance");
        tok.parametricTransferFrom(oldPod, 1, agent, 0, 5e18);

        // Discovering and revoking the forgotten oldAgent clears all remaining spender authority.
        vm.prank(oldPod);
        tok.approve(oldAgent, 0);
        assertEq(tok.nonZeroSpenderCount(oldPod), 0);
    }

    function test_PartialMigration_MergesParamsDeterministically() public {
        IAgenticToken tok = _token();

        // newPod already holds Commercial tokens in subId = 0 (speed = 8, quality = 6)
        vm.prank(newPod);
        engine.mint(newPod, 100e18, COMMERCIAL, 8, 6);

        // oldPod holds Commercial tokens in subId = 0 (speed = 4, quality = 8) and Nonprofit in subId = 1
        vm.startPrank(oldPod);
        engine.mint(oldPod, 50e18, NONPROFIT, 2, 5);
        tok.convertToSuper();
        tok.createSubAccount();
        tok.parametricTransfer(0, oldPod, 1, 50e18);
        engine.mint(oldPod, 100e18, COMMERCIAL, 4, 8);
        vm.stopPrank();

        // Immute-sector protection blocks merging Nonprofit tokens into Commercial subId = 0
        vm.prank(oldPod);
        vm.expectRevert("Immutable sector conflict");
        tok.parametricTransfer(1, newPod, 0, 50e18);

        // Partial same-sector migration merges mutable speed & quality deterministically
        vm.prank(oldPod);
        tok.parametricTransfer(0, newPod, 0, 100e18);

        // Independent recalculation: 100 + 100 = 200 tokens, speed = 6, quality = 6
        assertEq(tok.balanceOf(newPod), 200e18);
        assertEq(tok.speed(newPod, 0), 6);
        assertEq(tok.quality(newPod, 0), 6);
    }
}
