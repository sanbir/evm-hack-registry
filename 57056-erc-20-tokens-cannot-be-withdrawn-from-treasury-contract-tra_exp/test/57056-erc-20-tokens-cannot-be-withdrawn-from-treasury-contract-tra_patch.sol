// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Treasury gains an owner-only
// withdrawToken(token, target, value), the ERC-20 withdrawal Otim added as withdrawERC20
// (TOB-OTIM-4), and the model FeeToken gains the ERC-20 transfer the withdrawal calls.
// The Exploit and the run it performs are byte-for-byte the vulnerable file.
import "../patch/src/test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra.sol";

// Patch verification for finding 57056 (Treasury has no ERC-20 withdrawal).
// The control (the tokens stay locked on the original code) is the PoC's own test,
// test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57056PatchTest is Test {
    address internal constant RECIPIENT = address(0xBEEF);

    /// Same run, patched Treasury: the token withdrawal succeeds, so the run's check that the
    /// 1000 tokens stayed locked fails. Replaying the same steps shows the fees come out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("ERC20 was recoverable"));
        e.run();

        // The same steps as run(): deploy, collect 1000 fee tokens, send the same calldata.
        Treasury treasury = new Treasury();
        FeeToken token = new FeeToken();
        token.mint(address(treasury), 1000);
        assertEq(token.balanceOf(address(treasury)), 1000, "fees collected");

        (bool ok,) = address(treasury).call(
            abi.encodeWithSignature("withdrawToken(address,address,uint256)", address(token), RECIPIENT, 1000)
        );
        assertTrue(ok, "token withdrawal call succeeds");
        assertEq(token.balanceOf(address(treasury)), 0, "nothing left locked");
        assertEq(token.balanceOf(RECIPIENT), 1000, "all 1000 fee tokens recovered");
        emit log_named_uint("locked after withdrawToken", token.balanceOf(address(treasury)));
        emit log_named_uint("recovered", token.balanceOf(RECIPIENT));
    }

    /// The new withdrawal is owner-only and checked; the ETH withdrawal is unchanged.
    function test_patched_ownerWithdrawalsWork() public {
        Treasury treasury = new Treasury();
        FeeToken token = new FeeToken();
        assertEq(treasury.owner(), address(this), "deployer is owner");
        token.mint(address(treasury), 1000);

        // Partial withdrawal leaves the rest.
        treasury.withdrawToken(address(token), RECIPIENT, 400);
        assertEq(token.balanceOf(RECIPIENT), 400, "400 out");
        assertEq(token.balanceOf(address(treasury)), 600, "600 left");

        // A stranger cannot take the fees.
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("not owner"));
        treasury.withdrawToken(address(token), address(0xBAD), 600);

        // Zero target and over-withdrawal are rejected.
        vm.expectRevert(bytes("invalid target"));
        treasury.withdrawToken(address(token), address(0), 1);
        vm.expectRevert(bytes("insufficient"));
        treasury.withdrawToken(address(token), RECIPIENT, 601);

        treasury.withdrawToken(address(token), RECIPIENT, 600);
        assertEq(token.balanceOf(RECIPIENT), 1000, "all 1000 out");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury empty");

        // Native-ETH fees still withdraw as before.
        vm.deal(address(treasury), 1 ether);
        treasury.withdraw(RECIPIENT, 0.25 ether);
        assertEq(RECIPIENT.balance, 0.25 ether, "eth withdrawn");
        assertEq(address(treasury).balance, 0.75 ether, "eth left");
    }
}
