// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PosManagerVuln.removeCollateralWLpTo
// requires that `_posId` holds `_tokenId` before every withdrawal, partial or full, as INIT
// shipped after the audit. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/29590-h-02-wlp-tokens-could-be-stolen-code4rena-init-capital-init.sol";

// Patch verification for finding 29590 (INIT Capital [H-02], wLp tokens could be stolen).
// The control (the theft succeeds on the original code) is the PoC's own test,
// test/29590-h-02-wlp-tokens-could-be-stolen-code4rena-init-capital-init_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding29590PatchTest is Test {
    uint256 constant BOB_POS_ID = 1;
    uint256 constant ALICE_POS_ID = 2;
    uint256 constant BOB_TOKEN_ID = 1;
    uint256 constant ALICE_TOKEN_ID = 2;
    uint256 constant VICTIM_AMT = 100_000_000;

    address constant BOB = address(0xB0B);
    address constant ALICE = address(0xA11CE);

    /// Same attack, patched PosManager: Alice's partial withdrawal of Bob's tokenId through her
    /// own posId now hits the ownership check and reverts with NOT_CONTAIN. Bob's wLp keeps its
    /// full 100,000,000 and Alice receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token = exploit.lpToken();
        MockWrapLp wLp = exploit.wLp();

        vm.expectRevert(bytes("NOT_CONTAIN"));
        exploit.run();

        assertEq(token.balanceOf(ALICE), 0, "Alice stole nothing");
        assertEq(wLp.balanceOfLp(BOB_TOKEN_ID), 0, "run rolled back: nothing was wrapped");

        // Rebuild the exact pre-theft state outside run() (Bob 100,000,000, Alice dust) and
        // repeat the theft call step by step, so the victim's balance can be checked.
        PosManagerVuln pm = exploit.posManager();
        wLp.mintTo(BOB_TOKEN_ID, VICTIM_AMT);
        pm.addCollateralWLp(BOB_POS_ID, address(wLp), BOB_TOKEN_ID);
        wLp.mintTo(ALICE_TOKEN_ID, 1);
        pm.addCollateralWLp(ALICE_POS_ID, address(wLp), ALICE_TOKEN_ID);

        vm.expectRevert(bytes("NOT_CONTAIN"));
        pm.removeCollateralWLpTo(ALICE_POS_ID, address(wLp), BOB_TOKEN_ID, VICTIM_AMT - 1, ALICE);

        assertEq(token.balanceOf(ALICE), 0, "Alice still holds 0 LP");
        assertEq(wLp.balanceOfLp(BOB_TOKEN_ID), VICTIM_AMT, "Bob's wLp still backs 100,000,000");
        assertEq(token.balanceOf(address(wLp)), VICTIM_AMT + 1, "all LP still in the wrapper");
        assertTrue(pm.isCollateralized(address(wLp), BOB_TOKEN_ID), "Bob's wLp still collateralized");
        console2.log("Bob's wLp balance after the blocked theft");
        console2.log(wLp.balanceOfLp(BOB_TOKEN_ID));
    }

    /// The owner of a position can still withdraw its own wLp collateral: a partial withdrawal
    /// pays out and keeps the token listed, the final full withdrawal empties and unlists it.
    function test_patched_ownerCanWithdrawPartiallyAndFully() public {
        MockToken token = new MockToken();
        PosManagerVuln pm = new PosManagerVuln();
        MockWrapLp wLp = new MockWrapLp(address(pm), token);

        wLp.mintTo(BOB_TOKEN_ID, VICTIM_AMT);
        assertEq(pm.addCollateralWLp(BOB_POS_ID, address(wLp), BOB_TOKEN_ID), VICTIM_AMT, "amtIn");

        // Partial withdrawal by the holding position works.
        assertEq(pm.removeCollateralWLpTo(BOB_POS_ID, address(wLp), BOB_TOKEN_ID, 40_000_000, BOB), 40_000_000);
        assertEq(token.balanceOf(BOB), 40_000_000, "Bob got the partial amount");
        assertEq(wLp.balanceOfLp(BOB_TOKEN_ID), 60_000_000, "rest stays wrapped");
        assertTrue(pm.isCollateralized(address(wLp), BOB_TOKEN_ID), "still collateral");

        // Another position still cannot touch it, partially or fully.
        wLp.mintTo(ALICE_TOKEN_ID, 1);
        pm.addCollateralWLp(ALICE_POS_ID, address(wLp), ALICE_TOKEN_ID);
        vm.expectRevert(bytes("NOT_CONTAIN"));
        pm.removeCollateralWLpTo(ALICE_POS_ID, address(wLp), BOB_TOKEN_ID, 1, ALICE);
        vm.expectRevert(bytes("NOT_CONTAIN"));
        pm.removeCollateralWLpTo(ALICE_POS_ID, address(wLp), BOB_TOKEN_ID, 60_000_000, ALICE);

        // Full withdrawal of the remainder by Bob's position empties and unlists the token.
        assertEq(pm.removeCollateralWLpTo(BOB_POS_ID, address(wLp), BOB_TOKEN_ID, 60_000_000, BOB), 60_000_000);
        assertEq(token.balanceOf(BOB), VICTIM_AMT, "Bob got everything back");
        assertEq(wLp.balanceOfLp(BOB_TOKEN_ID), 0, "wLp emptied");
        assertFalse(pm.isCollateralized(address(wLp), BOB_TOKEN_ID), "unlisted after full withdrawal");

        // Once unlisted, the position no longer holds it: a further withdrawal is refused.
        vm.expectRevert(bytes("NOT_CONTAIN"));
        pm.removeCollateralWLpTo(BOB_POS_ID, address(wLp), BOB_TOKEN_ID, 0, BOB);

        // Alice's own dust is still hers to withdraw.
        assertEq(pm.removeCollateralWLpTo(ALICE_POS_ID, address(wLp), ALICE_TOKEN_ID, 1, ALICE), 1);
        assertEq(token.balanceOf(ALICE), 1, "Alice withdrew only her own dust");
    }
}
