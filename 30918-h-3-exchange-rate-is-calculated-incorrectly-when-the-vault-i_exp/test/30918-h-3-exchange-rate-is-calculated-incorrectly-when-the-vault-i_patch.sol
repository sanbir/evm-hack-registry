// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.open() stores the raw
// totalAssets/totalSupply snapshots, and _convertToShares keeps its single `+1`, so a
// closed-epoch claim converts at the same rate that sized the shares minted for the pool.
// This is the fix Amphor shipped (asynchronous-vault PR #104). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/30918-h-3-exchange-rate-is-calculated-incorrectly-when-the-vault-i.sol";

// Patch verification for finding 30918 (Amphor H-3, double `+1` on the closed-epoch rate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30918-h-3-exchange-rate-is-calculated-incorrectly-when-the-vault-i_exp.sol.
//
// Run offline: cd 30918-h-3-exchange-rate-is-calculated-incorrectly-when-the-vault-i_exp && forge test --offline -vv
contract AmphorExchangeRatePatchTest is Test {
    address constant PROFIT_SINK = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched vault: every attacker claim converts at the fair rate, the
    /// 30 minimal requests round down to 0 shares, and run() reverts on its own
    /// "no profit realized" check. Nothing reaches the profit sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockAsset asset = e.asset();
        Vault vault = e.vault();

        vm.expectRevert(bytes("no profit realized"));
        e.run();

        assertEq(asset.balanceOf(PROFIT_SINK), 0, "no profit reaches the sink");
        assertEq(e.totalAttackerRedeemed(), 0, "attacker redeemed nothing");
        assertEq(vault.totalSupply(), 0, "vault untouched");
    }

    /// The same steps replayed without the Exploit's final profit check, so the state
    /// after the attack can be inspected: the attacker accounts lose their deposits
    /// instead of profiting, and the legitimate user can claim everything they are owed.
    function test_patched_attackUnprofitable_legitUserClaimsInFull() public {
        (MockAsset asset, Vault vault, ProtocolUser alice) = _bootstrapAndClose();
        alice.approveAndRequest(vault, asset, 15e18);

        // Same rounding-optimal minimum the PoC's attacker uses.
        uint256 minToDeposit = (vault.lastSavedBalance() + 2) / (vault.totalSupply() + 2);
        AttackerAccount[] memory attackers = new AttackerAccount[](30);
        for (uint256 i = 0; i < 30; i++) {
            attackers[i] = new AttackerAccount();
            asset.mint(address(attackers[i]), minToDeposit);
            attackers[i].approveAndRequest(vault, asset, minToDeposit);
        }

        vault.open(vault.lastSavedBalance());

        uint256 deposited = minToDeposit * 30;
        uint256 redeemed;
        for (uint256 i = 0; i < 30; i++) {
            (, uint256 out) = attackers[i].claimAndRedeem(vault, address(0xBEEF));
            redeemed += out;
        }
        emit log_named_uint("attacker deposited", deposited);
        emit log_named_uint("attacker redeemed", redeemed);
        assertLe(redeemed, deposited, "attacker gets no profit");

        uint256 owed = vault.previewClaimDeposit(address(alice));
        emit log_named_uint("legit user owed shares", owed);
        emit log_named_uint("claimable pool shares", vault.claimableSiloShares());
        assertGe(vault.claimableSiloShares(), owed, "pool covers the legit user");
        assertEq(alice.claim(vault), owed, "legit user claims in full");
        assertEq(vault.balanceOf(address(alice)), 10 + owed, "legit user holds all their shares");
    }

    /// Honest flow through the patched settle/claim path: a deposit requested while the
    /// vault is closed converts at exactly the open-vault deposit rate, and the shares
    /// minted at open() cover every claim.
    function test_patched_closedEpochClaimMatchesOpenRate() public {
        (MockAsset asset, Vault vault, ProtocolUser alice) = _bootstrapAndClose();
        ProtocolUser bob = new ProtocolUser();
        asset.mint(address(bob), 7e18);

        uint256 lsb = vault.lastSavedBalance();
        uint256 supply = vault.totalSupply();
        alice.approveAndRequest(vault, asset, 15e18);
        bob.approveAndRequest(vault, asset, 7e18);

        vault.open(lsb);

        // Fair rate = the open-vault deposit formula at the epoch's NAV and supply.
        uint256 aliceExpected = 15e18 * (supply + 1) / (lsb + 1);
        uint256 bobExpected = 7e18 * (supply + 1) / (lsb + 1);
        assertEq(vault.previewClaimDeposit(address(alice)), aliceExpected, "alice: fair rate");
        assertEq(vault.previewClaimDeposit(address(bob)), bobExpected, "bob: fair rate");

        uint256 pool = vault.claimableSiloShares();
        assertEq(alice.claim(vault), aliceExpected, "alice claims");
        assertEq(bob.claim(vault), bobExpected, "bob claims");
        assertEq(vault.claimableSiloShares(), pool - aliceExpected - bobExpected, "pool covers both claims");
        emit log_named_uint("pool minted at open", pool);
        emit log_named_uint("alice + bob claimed", aliceExpected + bobExpected);
    }

    /// Same setup as the PoC: 1e18-1 donation, 1e18 bootstrap by the owner (this
    /// contract), a legit 10e18 deposit, then close(). Leaves the user 15e18 to request.
    function _bootstrapAndClose() internal returns (MockAsset asset, Vault vault, ProtocolUser alice) {
        asset = new MockAsset();
        vault = new Vault(address(asset));
        alice = new ProtocolUser();
        asset.mint(address(this), 2e18 - 1);
        asset.mint(address(alice), 25e18);
        asset.approve(address(vault), type(uint256).max);

        asset.transfer(address(vault), 1e18 - 1);
        vault.deposit(1e18, address(this));
        alice.approveAndDeposit(vault, asset, 10e18);
        vault.close();
    }
}
