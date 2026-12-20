// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): createLock now
// reverts InvalidVestingWallet unless factoryValid is set, the stand-in for
// WALLET_FACTORY.isValidWallet that EYWA shipped. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate.sol";

// Patch verification for finding 44331 (missing vesting-wallet validation in
// EscrowManager.createLock). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/44331-missing-validation-of-vesting-wallets-in-escrowmanagercreate_exp.sol.
//
// Run offline: forge test --offline -vv
contract EywaCreateLockPoisonWalletPatchTest is Test {
    /// Same attack, patched createLock: the unissued wallet is rejected, so the
    /// lock is never credited and the escrow never takes a poisoned wallet.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(EscrowManager.InvalidVestingWallet.selector);
        e.run();

        // run() mints inside the same call, so the revert rolls the mint back too.
        assertEq(e.escrow().lastLock(), 0, "no lock credited");
        assertEq(e.escrow().nextId(), 0, "no lock NFT minted");
        assertEq(e.eywa().balanceOf(address(e.escrow())), 0, "escrow holds 0 EYWA");
        assertEq(e.poison().noopCount(), 0, "transfer() was never reached");

        // Same wallets, already funded: createLock still refuses them and the
        // 1000 EYWA stays in the attacker wallet with no lock recorded.
        e.eywa().mint(address(e.poison()), 1000 ether);
        address[] memory wallets = new address[](2);
        wallets[0] = address(e.poison());
        wallets[1] = address(e.poison());
        EscrowManager escrow = e.escrow();
        vm.prank(address(e));
        vm.expectRevert(EscrowManager.InvalidVestingWallet.selector);
        escrow.createLock(1, address(e), wallets);

        assertEq(e.eywa().balanceOf(address(e.poison())), 1000 ether, "attacker wallet keeps 1000 EYWA");
        assertEq(e.eywa().balanceOf(address(e.escrow())), 0, "escrow still holds 0 EYWA");
        assertEq(e.escrow().lastLock(), 0, "lock still uncredited");
        assertEq(e.escrow().nextId(), 0, "still no lock NFT");
    }

    /// An honest factory-issued wallet can still lock: createLock pulls the
    /// wallet's EYWA into the escrow and credits exactly that amount.
    function test_patched_honestWalletStillLocks() public {
        MockToken eywa = new MockToken("EYWA", "EYWA", 18);
        EscrowManager escrow = new EscrowManager(eywa);
        HonestVestingWallet honest = new HonestVestingWallet(address(this), eywa);
        eywa.mint(address(honest), 1000 ether);
        escrow.setFactoryValid(address(honest), true);

        address[] memory wallets = new address[](1);
        wallets[0] = address(honest);
        escrow.createLock(1, address(this), wallets);

        assertEq(eywa.balanceOf(address(escrow)), 1000 ether, "honest transfer escrows 1000");
        assertEq(eywa.balanceOf(address(honest)), 0, "honest wallet is emptied");
        assertEq(escrow.lastLock(), 1000 ether, "honest lock matches the tokens pulled");
        assertEq(escrow.ownerOf(1), address(this), "lock recorded for the caller");
    }
}
