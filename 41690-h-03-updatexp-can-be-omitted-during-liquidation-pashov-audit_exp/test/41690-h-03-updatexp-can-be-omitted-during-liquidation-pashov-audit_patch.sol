// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultManagerV5.liquidate
// calls dyadXP.updateXP(id) immediately after dyad.burn, as Pashov H-03 recommends
// and as this contract already does in burnDyad. Everything else is the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit.sol";

// Patch verification for finding 41690 (updateXP omitted during liquidation).
// The control (the snapshot stays stale on the original code) is the PoC's own test,
// test/41690-h-03-updatexp-can-be-omitted-during-liquidation-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41690PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant ID = 1;
    uint256 internal constant TO = 2;
    uint256 internal constant REF = 3;
    uint256 internal constant EMPTY = 4;
    uint256 internal constant EMPTY_TO = 5;

    uint256 internal constant KERO = 1_000e18;
    uint256 internal constant WETH_IN = 1e18;
    uint256 internal constant INIT_DEBT = 1_600e18;
    uint256 internal constant LIQ = 800e18;
    uint256 internal constant POST_DEBT = 800e18;
    uint256 internal constant SEIZED = 0.44e18;

    /// Same run, patched manager: liquidate resyncs the snapshot to 800e18, so the
    /// exploit's check that it stayed at 1600e18 reverts and nothing is minted to SINK.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.warp(block.timestamp + 1 days);

        vm.expectRevert(bytes("expected stale snapshot debt"));
        e.run();

        // run() rolled back. The constructor never seeded the note, so debt, collateral
        // and the XP snapshot are untouched and the sink holds no XP-LOSS.
        assertEq(e.marker().balanceOf(SINK), 0, "no excess minted");
        assertEq(e.dyad().mintedDyad(ID), 0, "debt untouched");
        assertEq(e.vault().id2asset(ID), 0, "collateral untouched");
        (,,,, uint256 stored) = e.xp().noteData(ID);
        assertEq(stored, 0, "snapshot untouched");
        console2.log("patched sink XP-LOSS", e.marker().balanceOf(SINK));
    }

    /// An honest liquidation still seizes the wETH and leaves the XP snapshot equal
    /// to the post-burn debt, including when the note has no collateral at all.
    function test_patched_liquidationResyncsDebtAndSeizesWeth() public {
        Exploit e = new Exploit();
        VaultManagerV5 manager = e.vm();
        uint256 t0 = block.timestamp;

        manager.registerNote(ID);
        manager.registerNote(TO);
        manager.registerNote(REF);

        e.kero().seedDeposit(ID, KERO);
        manager.seedDebt(ID, address(this), INIT_DEBT);
        e.vault().seedDeposit(ID, WETH_IN);
        e.licenser().license(address(e.vault()), true);
        manager.addVault(ID, address(e.vault()));
        manager.syncXP(ID);

        e.kero().seedDeposit(REF, KERO);
        manager.setDebt(REF, INIT_DEBT);
        manager.syncXP(REF);
        manager.setDebt(REF, POST_DEBT);
        manager.syncXP(REF);

        (address[] memory vaults, uint256[] memory amounts) = manager.liquidate(ID, TO, LIQ);

        assertEq(vaults.length, 1, "one vault");
        assertEq(vaults[0], address(e.vault()), "weth vault");
        assertEq(amounts[0], SEIZED, "0.44 wETH seized");
        assertEq(e.vault().id2asset(ID), WETH_IN - SEIZED, "note keeps the rest");
        assertEq(e.vault().id2asset(TO), SEIZED, "liquidator note received wETH");
        assertEq(e.kero().id2asset(ID), KERO, "kerosene not in this vault set");
        assertEq(e.dyad().mintedDyad(ID), POST_DEBT, "debt halved");
        assertEq(e.dyad().balanceOf(address(this)), POST_DEBT, "liquidator burned 800e18");
        (,,,, uint256 stored) = e.xp().noteData(ID);
        assertEq(stored, POST_DEBT, "snapshot follows the burn");
        (,,,, uint256 refStored) = e.xp().noteData(REF);
        assertEq(refStored, POST_DEBT, "reference snapshot");

        // A note with no collateral still has its debt burned and its snapshot cleared.
        // totalValue == 0 returns before the vault loop; the resync is already done.
        manager.registerNote(EMPTY);
        manager.registerNote(EMPTY_TO);
        manager.seedDebt(EMPTY, address(this), 100e18);
        manager.syncXP(EMPTY);
        manager.liquidate(EMPTY, EMPTY_TO, 100e18);
        assertEq(e.dyad().mintedDyad(EMPTY), 0, "empty note debt cleared");
        (,,,, uint256 emptyStored) = e.xp().noteData(EMPTY);
        assertEq(emptyStored, 0, "empty note snapshot cleared");

        e.xp().setNow(t0 + 1 days);
        uint256 xpId = e.xp().balanceOfNote(ID);
        uint256 xpRef = e.xp().balanceOfNote(REF);
        assertEq(xpId, xpRef, "one day of XP matches the resynced reference");
        assertGt(xpId, 0, "XP still accrues");
        assertEq(e.marker().balanceOf(SINK), 0, "no integrity loss marked");

        console2.log("patched stored dyadMinted", stored);
        console2.log("patched seized wETH", amounts[0]);
        console2.log("patched balanceOfNote", xpId);
    }
}
