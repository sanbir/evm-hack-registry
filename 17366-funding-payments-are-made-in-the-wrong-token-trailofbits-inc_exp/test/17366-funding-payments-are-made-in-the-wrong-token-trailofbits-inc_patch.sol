// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ClearingHouse._settleUserFundingPayments
// multiplies each market's vBase funding figure by that market's indexPrice before vault.settlePnL,
// as Trail of Bits recommends (TOB-INC-6), and Vault.settlePnL credits UA, the ledger settlePnL
// updates in the reviewed code. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc.sol";

// Patch verification for finding 17366 (funding payments are made in the wrong token).
// The control (Alice is paid 0.05 vBase and 0 UA on the original code) is the PoC's own test,
// test/17366-funding-payments-are-made-in-the-wrong-token-trailofbits-inc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding17366PatchTest is Test {
    address internal constant ALICE = 0x00000000000000000000000000000000000000A1;

    /// Same run, patched clearing house: Alice's 0.05 vBase of funding is converted at the
    /// 20,000 UA index and paid as 1,000 UA. The exploit's check that she holds 0.05 vBase
    /// fails, so run() reverts with "token A".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token vBase = e.vBase();
        Token ua = e.ua();
        Perpetual perpetual = e.perpetual();

        vm.expectRevert(bytes("token A"));
        e.run();

        // The revert rolled the run back: nothing was paid in the wrong token.
        assertEq(vBase.balanceOf(ALICE), 0, "no vBase paid");
        assertEq(ua.balanceOf(ALICE), 0, "run rolled back");
        assertEq(perpetual.userCum(), 0, "funding not marked settled");

        // The same settlement, made directly, pays the index-converted funding in UA.
        e.clearing().settle(ALICE);
        assertEq(ua.balanceOf(ALICE), 1000 ether, "1000 UA paid");
        assertEq(vBase.balanceOf(ALICE), 0, "no vBase paid");
        assertEq(perpetual.userCum(), perpetual.globalCum(), "funding settled");
        console2.log("patched UA paid", ua.balanceOf(ALICE));
        console2.log("patched vBase paid", vBase.balanceOf(ALICE));
    }

    /// Funding still settles once per gap, at the market's own index: a 2 vBase short with a
    /// 0.01 gap at an index of 1,500 is paid 30 UA, and a second settle pays nothing.
    function test_patched_fundingSettlesInUaAtTheIndex() public {
        (Token vBase, Token ua, Perpetual perpetual, ClearingHouse clearing) = _deploy(0.01e18, 2e18, 1500e18);

        clearing.settle(ALICE);
        assertEq(ua.balanceOf(ALICE), 30 ether, "0.01 x 2 vBase x 1500 = 30 UA");
        assertEq(vBase.balanceOf(ALICE), 0, "no vBase");
        assertEq(perpetual.userCum(), 0.01e18, "cumulative recorded");

        clearing.settle(ALICE);
        assertEq(ua.balanceOf(ALICE), 30 ether, "no second payment for the same gap");
    }

    /// Only the clearing house can settle PnL in the vault, as before.
    function test_patched_settlePnLStillRestricted() public {
        (, Token ua,,) = _deploy(0.05e18, 1e18, 20_000e18);
        Vault vault = Vault(_lastVault);
        vm.prank(ALICE);
        vm.expectRevert(bytes("ch"));
        vault.settlePnL(ALICE, 1000 ether);
        assertEq(ua.balanceOf(ALICE), 0, "nothing minted");
    }

    address internal _lastVault;

    function _deploy(int256 rate, int256 pos, int256 index)
        internal
        returns (Token vBase, Token ua, Perpetual perpetual, ClearingHouse clearing)
    {
        vBase = new Token();
        ua = new Token();
        perpetual = new Perpetual(rate, pos, index);
        Vault vault = new Vault(vBase, ua, index);
        clearing = new ClearingHouse(perpetual, vault);
        vault.setClearingHouse(address(clearing));
        _lastVault = address(vault);
    }
}
