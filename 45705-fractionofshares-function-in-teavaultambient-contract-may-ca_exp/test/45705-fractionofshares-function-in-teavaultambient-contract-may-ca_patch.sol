// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault._fractionOfShares
// calls _mulDivRoundingUp only when _isRoundingUp is true and floors with _mulDiv
// when it is false, as Zokyo recommends. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45705-fractionofshares-function-in-teavaultambient-contract-may-ca.sol";

// Patch verification for finding 45705 (TeaVaultAmbient._fractionOfShares rounds the wrong way).
// The control (the deposit mints 2 shares and withdraws 120 on the original code) is the
// PoC's own test, test/45705-fractionofshares-function-in-teavaultambient-contract-may-ca_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45705PatchTest is Test {
    /// Same run, patched vault: the 100 asset deposit floors 1.5 shares to 1, so the
    /// exploit's check that it was minted 2 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        Vault vault = e.vault();

        vm.expectRevert(bytes("rounded up to 2 shares"));
        e.run();

        // Nothing moved: the LP's 200 assets and 3 shares are intact.
        assertEq(token.balanceOf(address(vault)), 200 ether, "vault keeps 200");
        assertEq(token.balanceOf(address(e)), 100 ether, "depositor keeps its 100");
        assertEq(vault.totalShares(), 3, "no shares minted");
        assertEq(vault.sharesOf(e.VICTIM()), 3, "victim shares");

        // The same deposit, made directly against the same state, gets 1 share and
        // redeems 75: the rounding stays with the vault.
        token.mint(address(this), 100 ether);
        token.approve(address(vault), 100 ether);
        uint256 minted = vault.deposit(100 ether);
        assertEq(minted, 1, "floor of 1.5 is 1");
        uint256 out = vault.withdraw(minted);
        assertEq(out, 75 ether, "1 of 4 shares of 300");
        assertEq(token.balanceOf(address(vault)), 225 ether, "LPs keep the rounding");
        console2.log("patched deposit mints", minted);
        console2.log("patched withdraw returns", out);
    }

    /// The patched vault still serves honest users: exact deposits and withdrawals are
    /// unchanged, and inexact ones round against the user in both directions.
    function test_patched_depositWithdrawRoundAgainstUser() public {
        ERC20 token = new ERC20();
        Vault vault = new Vault(token, false); // the same unfixed-mode vault the exploit deploys
        token.mint(address(vault), 200 ether);
        vault.seed(address(0xBEEF), 200, 200 ether);

        // Exact quotient: 200 * 50e18 / 200e18 = 50 shares, same as before the fix.
        token.mint(address(this), 60 ether);
        token.approve(address(vault), 60 ether);
        assertEq(vault.deposit(50 ether), 50, "exact deposit");
        assertEq(vault.totalShares(), 250, "total shares");
        assertEq(vault.totalAssets(), 250 ether, "total assets");

        // Second deposit: 250 * 10e18 / 250e18 = 10 shares.
        assertEq(vault.deposit(10 ether), 10, "second exact deposit");
        assertEq(vault.sharesOf(address(this)), 60, "user shares");

        // Exact withdrawal: 260e18 * 60 / 260 = 60e18.
        uint256 out = vault.withdraw(60);
        assertEq(out, 60 ether, "full value back");
        assertEq(token.balanceOf(address(this)), 60 ether, "user made whole");
        assertEq(token.balanceOf(address(vault)), 200 ether, "LP backing untouched");

        // Inexact withdrawal floors: 3 shares of a 7-share, 10e18 vault is 4.285..e18.
        ERC20 t2 = new ERC20();
        Vault v2 = new Vault(t2, false);
        t2.mint(address(v2), 10 ether);
        v2.seed(address(this), 7, 10 ether);
        uint256 got = v2.withdraw(3);
        assertEq(got, uint256(10 ether) * 3 / 7, "withdraw floors");
        assertEq(t2.balanceOf(address(v2)) + got, 10 ether, "conserved");
    }
}
