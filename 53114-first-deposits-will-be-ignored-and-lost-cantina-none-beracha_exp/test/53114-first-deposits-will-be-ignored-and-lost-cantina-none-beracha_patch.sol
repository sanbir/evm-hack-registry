// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositContract.deposit
// seeds depositCount from genesisCount before enqueueing, the genesis initialization
// Berachain shipped (mainnet genesis in 3ae16e4b; local set-deposit-storage in #2402).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha.sol";

// Patch verification for finding 53114 (first post-genesis deposit overwrites index 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha_exp.sol.
//
// Run offline: cd 53114-first-deposits-will-be-ignored-and-lost-cantina-none-beracha_exp && forge test --offline -vv
contract Finding53114PatchTest is Test {
    bytes32 constant GENESIS = bytes32(uint256(0x8dc9));
    bytes32 constant NEWKEY = bytes32(uint256(0x1122));
    bytes32 constant NEXTKEY = bytes32(uint256(0x3344));

    /// Same Exploit, patched deposit contract: the first live deposit is stored at
    /// index 1, genesis index 0 is unchanged, and run() reverts on "not overwritten".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("not overwritten"));
        e.run();

        // run() rolled back: genesis is intact and the 1 ETH is still with the depositor.
        (bytes32 pubkey, uint256 amount, bool exists) = e.store().deposits(0);
        assertTrue(exists, "genesis slot");
        assertEq(pubkey, e.GENESIS(), "genesis pubkey");
        assertEq(amount, 32 ether, "genesis amount");
        assertEq(e.vault().depositCount(), 0, "counter rolled back");
        assertEq(e.ethToken().balanceOf(address(e.vault())), 0, "no eth locked");
        assertEq(e.ethToken().balanceOf(address(e)), 1 ether, "depositor keeps 1 ETH");

        // Same deposit the exploit performs, observed without its overwrite requires:
        // the live counter starts at genesisCount, so the new key lands at index 1.
        vm.startPrank(address(e));
        e.ethToken().approve(address(e.vault()), 1 ether);
        e.vault().deposit(e.NEWKEY(), 1 ether);
        vm.stopPrank();

        (pubkey, amount, exists) = e.store().deposits(0);
        assertTrue(exists, "genesis still present");
        assertEq(pubkey, e.GENESIS(), "genesis not overwritten");
        assertEq(amount, 32 ether, "genesis amount kept");

        (pubkey, amount, exists) = e.store().deposits(1);
        assertTrue(exists, "new index allocated");
        assertEq(pubkey, e.NEWKEY(), "new pubkey at index 1");
        assertEq(amount, 1 ether, "new amount");
        assertEq(e.vault().depositCount(), 2, "counter past genesis");
        assertEq(e.ethToken().balanceOf(address(e.vault())), 1 ether, "deposit credited");
    }

    /// Honest deposits after genesis still pull ETH and occupy the next free indexes.
    function test_patched_depositAllocatesNextIndex() public {
        EthToken ethToken = new EthToken();
        DepositStore store = new DepositStore();
        DepositContract vault = new DepositContract(ethToken, store);
        store.seedGenesis(0, GENESIS, 32 ether);

        ethToken.mint(address(this), 2 ether);
        ethToken.approve(address(vault), 2 ether);

        vault.deposit(NEWKEY, 1 ether);
        vault.deposit(NEXTKEY, 1 ether);

        (bytes32 pubkey, uint256 amount, bool exists) = store.deposits(0);
        assertTrue(exists, "genesis slot");
        assertEq(pubkey, GENESIS, "genesis pubkey");
        assertEq(amount, 32 ether, "genesis amount");

        (pubkey, amount, exists) = store.deposits(1);
        assertTrue(exists, "first live slot");
        assertEq(pubkey, NEWKEY, "first live pubkey");
        assertEq(amount, 1 ether, "first live amount");

        (pubkey, amount, exists) = store.deposits(2);
        assertTrue(exists, "second live slot");
        assertEq(pubkey, NEXTKEY, "second live pubkey");
        assertEq(amount, 1 ether, "second live amount");

        assertEq(vault.depositCount(), 3, "two live deposits after genesis");
        assertEq(store.genesisCount(), 1, "genesis count");
        assertEq(ethToken.balanceOf(address(vault)), 2 ether, "both deposits held");
        assertEq(ethToken.balanceOf(address(this)), 0, "depositor spent 2 ETH");
    }
}
