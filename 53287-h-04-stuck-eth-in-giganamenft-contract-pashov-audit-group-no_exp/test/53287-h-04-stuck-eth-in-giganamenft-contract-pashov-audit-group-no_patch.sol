// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GigaNameNFT gains
// the manager withdraw that GameNFT now exposes on the deployed collection,
// and Exploit.run() (the NFT's manager) calls it after the mint, before it
// reads the balance. Everything else is byte-for-byte the vulnerable file.
import "../patch/src/test/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no.sol";

// Patch verification for finding 53287 (stuck ETH in GigaNameNFT).
// The control (the mint fee stays with no withdraw on the original code) is the
// PoC's own test, test/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53287PatchTest is Test {
    address internal constant STRANGER = address(0xBAD);

    /// Same run, patched NFT. In the patched run() the manager (Exploit, which
    /// deployed the NFT) withdraws the mint fee before the balance is read, so
    /// the PoC's own `require(stuck == FEE, "stuck")` fails: nothing is left in
    /// GigaNameNFT and no STUCK-ETH is minted to the probe.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GigaNameNFT nft = e.buggy();
        Harm harm = e.harm();
        assertEq(nft.manager(), address(e), "deployer is manager");

        vm.expectRevert(bytes("stuck"));
        e.run{value: 2 ether}();

        assertEq(harm.balanceOf(e.SINK()), 0, "no STUCK-ETH minted");
        assertEq(address(nft).balance, 0, "nothing held in the NFT");
        assertEq(e.stuck(), 0, "stuck not recorded");
        emit log_named_uint("STUCK-ETH minted to probe", harm.balanceOf(e.SINK()));
        emit log_named_uint("nft balance", address(nft).balance);
    }

    /// The step the patched run takes, outside the reverting check: after the
    /// mint the manager withdraws the 1 ETH and GigaNameNFT reads 0.
    function test_patched_managerRecoversFeeAfterMint() public {
        Exploit e = new Exploit();
        GigaNameNFT nft = e.buggy();
        Manager manager = e.manager();

        vm.deal(address(e), 1 ether);
        vm.prank(address(e));
        nft.mintUsername{value: 1 ether}();
        assertEq(nft.nextId(), 1, "mint recorded");
        assertEq(address(nft).balance, 1 ether, "fee collected");

        vm.prank(address(e));
        nft.withdraw(1 ether, payable(address(manager)));
        assertEq(address(nft).balance, 0, "fee left the NFT");
        assertEq(address(manager).balance, 1 ether, "manager received the fee");
        emit log_named_uint("nft after withdraw", address(nft).balance);
        emit log_named_uint("manager after withdraw", address(manager).balance);
    }

    /// Honest mint still works, the manager can pull a partial amount, and a
    /// stranger cannot take the fee.
    function test_patched_managerWithdrawsMintFee() public {
        GigaNameNFT nft = new GigaNameNFT();
        Manager recipient = new Manager();
        assertEq(nft.manager(), address(this), "deployer is manager");

        nft.mintUsername{value: 1 ether}();
        assertEq(nft.nextId(), 1, "id incremented");
        assertEq(address(nft).balance, 1 ether, "fee held");

        vm.prank(STRANGER);
        vm.expectRevert(bytes("manager"));
        nft.withdraw(1 ether, payable(address(recipient)));
        assertEq(address(nft).balance, 1 ether, "stranger took nothing");

        nft.withdraw(0.4 ether, payable(address(recipient)));
        assertEq(address(nft).balance, 0.6 ether, "partial withdraw");
        assertEq(address(recipient).balance, 0.4 ether, "recipient received 0.4");

        nft.withdraw(0.6 ether, payable(address(recipient)));
        assertEq(address(nft).balance, 0, "nft emptied");
        assertEq(address(recipient).balance, 1 ether, "recipient received the fee");

        vm.expectRevert(bytes("Transfer failed"));
        nft.withdraw(1, payable(address(recipient)));
    }

    receive() external payable {}
}
