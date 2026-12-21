// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): disableSessionKey
// reads sessionData[key][targetWallet].validUntil, the C-03 change Etherspot
// shipped in commit bbbbf94. Everything else is the vulnerable file, including
// Exploit and CredibleAccountModuleFixed.
import "../patch/src/test/61405-c-03-wrong-wallet-validation-in-disablesessionkey-when-calle.sol";

// Patch verification for finding 61405 (disableSessionKey checks msg.sender, not the session wallet).
// The control (the disabler clears a live unclaimed session and 1,000 USDC is spent) is the PoC's
// own test, test/61405-c-03-wrong-wallet-validation-in-disablesessionkey-when-calle_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61405PatchTest is Test {
    /// Same attack, patched module: the same Exploit contracts and the same
    /// mint / enable / disableSessionKey sequence. disableSessionKey reverts
    /// LockedTokensNotClaimed, so the live session stays and the 1,000 USDC
    /// is not spent. (run() itself is not used here: its mint and enable sit
    /// inside the same call, so a revert would roll the 1,000 back to zero
    /// and hide the lock.)
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CredibleAccountModule module = e.module();
        Usdc token = e.token();
        Wallet wallet = e.wallet();
        token.mint(address(wallet), module.LOCKED());
        wallet.enable(module.SESSION(), 1, type(uint48).max, module.LOCKED());
        assertEq(module.lockedOf(address(wallet)), 1_000e18, "locked before");
        assertEq(token.balanceOf(address(wallet)), 1_000e18, "wallet holds 1000");

        address session = module.SESSION();
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.LockedTokensNotClaimed.selector, session));
        vm.prank(address(e));
        module.disableSessionKey(session);

        (, , uint48 until, bool live) = module.sessionData(session, address(wallet));
        assertEq(until, type(uint48).max, "victim validUntil still live");
        assertTrue(live, "session still live");
        assertEq(module.disabledFor(), address(0), "key not removed");
        assertEq(module.lockedOf(address(wallet)), 1_000e18, "1000 stays locked");

        try wallet.spend(address(this), 1_000e18) {
            fail();
        } catch {}

        assertEq(wallet.spent(), 0, "spend did not move tokens");
        assertEq(token.balanceOf(address(wallet)), 1_000e18, "wallet still holds 1000");
        assertEq(token.balanceOf(address(this)), 0, "caller received nothing");
        console2.log("patched disable reverted; lockedOf");
        console2.log(module.lockedOf(address(wallet)));
        console2.log("wallet USDC");
        console2.log(token.balanceOf(address(wallet)));
        console2.log("caller USDC");
        console2.log(token.balanceOf(address(this)));
    }

    /// Honest flows through the patched disableSessionKey: a live unclaimed session
    /// stays locked, and after expiry the disabler can remove it so the wallet can spend.
    function test_patched_disableAfterExpiryStillWorks() public {
        Usdc token = new Usdc();
        CredibleAccountModule module = new CredibleAccountModule();
        Wallet wallet = new Wallet(token, ModuleBase(address(module)));
        token.mint(address(wallet), 1_000e18);
        uint48 until = uint48(block.timestamp + 1 days);
        wallet.enable(module.SESSION(), 1, until, module.LOCKED());
        assertEq(module.lockedOf(address(wallet)), 1_000e18, "locked while live");

        try module.disableSessionKey(module.SESSION()) {
            fail();
        } catch (bytes memory err) {
            assertEq(
                bytes4(err),
                ModuleBase.LockedTokensNotClaimed.selector,
                "live unclaimed session stays"
            );
        }
        (, , uint48 liveUntil, bool live) = module.sessionData(module.SESSION(), address(wallet));
        assertEq(liveUntil, until, "victim validUntil still live");
        assertTrue(live, "session still live");
        assertEq(module.disabledFor(), address(0), "key not removed");
        assertEq(module.lockedOf(address(wallet)), 1_000e18, "1000 stays locked");

        try wallet.spend(address(this), 1_000e18) {
            fail();
        } catch {}
        assertEq(wallet.spent(), 0, "locked balance cannot be spent");
        assertEq(token.balanceOf(address(wallet)), 1_000e18, "1000 unspent");
        assertEq(token.balanceOf(address(this)), 0, "caller received nothing");

        vm.warp(uint256(until) + 1);
        module.disableSessionKey(module.SESSION());
        assertEq(module.disabledFor(), address(wallet), "expired key removed");
        assertEq(module.lockedOf(address(wallet)), 0, "lock released after expiry");
        (, , uint48 goneUntil, bool stillLive) = module.sessionData(module.SESSION(), address(wallet));
        assertEq(goneUntil, 0, "session data cleared");
        assertFalse(stillLive, "session not live");

        wallet.spend(address(this), 1_000e18);
        assertEq(wallet.spent(), 1_000e18, "spend after disable");
        assertEq(token.balanceOf(address(wallet)), 0, "wallet paid the 1000");
        assertEq(token.balanceOf(address(this)), 1_000e18, "recipient received 1000");
        console2.log("expired disable released lock; recipient USDC");
        console2.log(token.balanceOf(address(this)));
    }
}
