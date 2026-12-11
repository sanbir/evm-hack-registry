// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdrawalRequestForUser is
// removed from TradableSideVault, which is how Tradable resolved the Zokyo finding
// ("Acknowledged and removed these methods"). The Exploit sends the same calldata as before
// (it reaches the old selector through ITradableSideVaultV1).
import "../patch/src/test/44920-missing-onlygelatorelay-modifier-zokyo-none-tradable-markdow.sol";

// Patch verification for finding 44920 (missing onlyGelatoRelay on the ForUser functions).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44920-missing-onlygelatorelay-modifier-zokyo-none-tradable-markdow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44920PatchTest is Test {
    address constant GELATO = address(0x3333);

    /// Same attack, patched vault: the withdrawal request hits no function and reverts,
    /// so the vault keeps its 1000 tokens and the exploit gets nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        TradableSideVault vault = e.vault();
        assertEq(token.balanceOf(address(vault)), 1000 ether, "setup: vault holds 1000");
        assertTrue(address(e) != vault.gelato(), "setup: caller is not gelato");

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(token.balanceOf(address(vault)), 1000 ether, "vault kept 1000");
        assertEq(token.balanceOf(address(e)), 0, "caller received nothing");
        emit log_named_uint("patched_vault_balance", token.balanceOf(address(vault)));
        emit log_named_uint("patched_caller_balance", token.balanceOf(address(e)));
    }

    /// The entry point is gone for every caller, the relay included: with Context's
    /// _msgSender() an onlyGelatoRelay-gated version would pay the relay itself, so
    /// removal leaves no "ForUser" payout path at all.
    function test_patched_noCallerCanUseForUserWithdrawal() public {
        MockToken token = new MockToken();
        TradableSideVault vault = new TradableSideVault(token, GELATO);
        token.mint(address(vault), 1000 ether);

        bytes memory call = abi.encodeWithSelector(
            ITradableSideVaultV1.withdrawalRequestForUser.selector,
            TradableSideVault.WithdrawalType.Stake,
            address(token),
            uint256(1 ether)
        );

        vm.prank(address(0xB0B));
        (bool okUser,) = address(vault).call(call);
        assertFalse(okUser, "outside caller cannot withdraw");

        vm.prank(GELATO);
        (bool okRelay,) = address(vault).call(call);
        assertFalse(okRelay, "relay cannot withdraw to itself either");

        assertEq(token.balanceOf(address(vault)), 1000 ether, "vault kept 1000");
        assertEq(token.balanceOf(address(0xB0B)), 0, "outside caller got nothing");
        assertEq(token.balanceOf(GELATO), 0, "relay got nothing");
    }

    /// The rest of the patched vault is unchanged: it deploys with the same configuration,
    /// keeps the relay address, and holds and receives the token like before.
    function test_patched_vaultConfigAndCustodyUnchanged() public {
        MockToken token = new MockToken();
        TradableSideVault vault = new TradableSideVault(token, GELATO);

        assertEq(address(vault.token()), address(token), "token stored");
        assertEq(vault.gelato(), GELATO, "relay stored");

        token.mint(address(this), 600 ether);
        token.transfer(address(vault), 600 ether);
        token.mint(address(vault), 400 ether);
        assertEq(token.balanceOf(address(vault)), 1000 ether, "vault receives and holds deposits");
        assertEq(token.balanceOf(address(this)), 0, "depositor balance moved to the vault");
    }
}
