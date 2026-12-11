// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TempleGold.send() reverts
// with NonTransferrable only when an EOA names a destination other than itself. A
// contract wallet (the multisig) may name its own wallet on the destination chain.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// run it performs.
import "../patch/src/test/35290-incompatibility-with-multisig-wallets-in-templegoldsend-func.sol";

// Patch verification for finding 35290 (TempleGold.send() breaks multisig wallets).
// The control (the multisig's bridge reverts on the original code) is the PoC's own test,
// test/35290-incompatibility-with-multisig-wallets-in-templegoldsend-func_exp.sol.
//
// Run offline: forge test --offline -vv
contract TempleGoldMultisigPatchTest is Test {
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function _param(address to, uint256 amount) internal pure returns (SendParam memory) {
        return SendParam({dstEid: 30110, to: bytes32(uint256(uint160(to))), amountLD: amount, minAmountLD: amount});
    }

    /// Same run, patched TempleGold: the multisig's bridge to its own Arbitrum wallet now
    /// goes through, so the run's check that it reverted fails and the run is rolled back.
    /// Then the same bridge, made directly, succeeds and debits exactly 1 TEMPLE.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TempleGold tg = e.templeGold();
        Multisig mainnet = e.multisigMainnet();
        Multisig arb = e.multisigArb();
        assertEq(tg.balanceOf(address(mainnet)), 100 ether, "setup: 100 TEMPLE");

        vm.expectRevert(bytes("harm not demonstrated: multisig cross-chain send unexpectedly succeeded"));
        e.run();
        assertFalse(e.multisigSendReverted(), "run rolled back");

        // The ordinary bridge to the user's own multisig on the destination chain works.
        (bool ok, bytes4 errSel) = mainnet.bridge(tg, _param(address(arb), 1 ether), MessagingFee(0), address(mainnet));
        assertTrue(ok, "multisig bridges to its own Arbitrum wallet");
        assertEq(errSel, bytes4(0), "no revert data");
        assertEq(tg.balanceOf(address(mainnet)), 99 ether, "exactly 1 TEMPLE debited");
        console2.log("multisig balance after bridging 1 TEMPLE to its Arbitrum wallet");
        console2.log(tg.balanceOf(address(mainnet)));
    }

    /// EOAs keep the original rule: an EOA can bridge to itself, and only to itself.
    function test_patched_eoaStillOnlyBridgesToSelf() public {
        TempleGold tg = new TempleGold();
        tg.mint(alice, 10 ether);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ITempleGold.NonTransferrable.selector, alice, bob));
        tg.send(_param(bob, 1 ether), MessagingFee(0), alice);
        assertEq(tg.balanceOf(alice), 10 ether, "nothing debited");

        vm.prank(alice);
        (, OFTReceipt memory r) = tg.send(_param(alice, 1 ether), MessagingFee(0), alice);
        assertEq(r.amountSentLD, 1 ether, "sent");
        assertEq(r.amountReceivedLD, 1 ether, "received");
        assertEq(tg.balanceOf(alice), 9 ether, "self-bridge debits the sender");
    }

    /// A multisig can still bridge to itself, and can never spend more than it holds.
    function test_patched_multisigSelfSendAndBalanceLimit() public {
        TempleGold tg = new TempleGold();
        Multisig wallet = new Multisig();
        Multisig other = new Multisig();
        tg.mint(address(wallet), 5 ether);

        (bool ok,) = wallet.bridge(tg, _param(address(wallet), 2 ether), MessagingFee(0), address(wallet));
        assertTrue(ok, "self-bridge");
        assertEq(tg.balanceOf(address(wallet)), 3 ether, "2 debited");

        (bool tooMuch,) = wallet.bridge(tg, _param(address(other), 4 ether), MessagingFee(0), address(wallet));
        assertFalse(tooMuch, "cannot bridge more than its balance");
        assertEq(tg.balanceOf(address(wallet)), 3 ether, "balance unchanged");
    }
}
